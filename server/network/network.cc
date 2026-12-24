// SPDX-License-Identifier: Apache-2.0
#include "network/network.h"
#include "network/phone.h"
#include "network/tcp_tls.h"
#include "mcp/http.h"
#include "ingest/protocol.h"

#include <arpa/inet.h>
#include <chrono>
#include <cstring>
#include <map>
#include <memory>
#include <openssl/err.h>
#include <openssl/hmac.h>
#include <openssl/ssl.h>
#include <hv/hlog.h>
#include <hv/hloop.h>

namespace clip {
namespace {
using namespace std::chrono_literals;
using Clock = std::chrono::steady_clock;
using Context = std::unique_ptr<SSL_CTX, decltype(&SSL_CTX_free)>;

constexpr size_t MaxRequest = 16 * 1024, MaxResponse = 256 * 1024, Mtu = 1200;

// libhv owns all sockets, timers, address selection and output backpressure.
// OpenSSL consumes and produces ciphertext via BIOs. No socket is shared
// between two readers, including the UDP socket multiplexing DTLS peers.
class Connection {
    Store &store_;
    hio_t *io_;
    const std::string &cookieKey_;
    sockaddr_in peer_{};
    std::unique_ptr<SSL, decltype(&SSL_free)> ssl_;
    Clock::time_point started_ = Clock::now(), last_ = started_;
    bool ready_ = false;
    std::string handle_, frame_;
    PhoneSession phone_;
    std::unique_ptr<mcp::Request> http_;
    std::optional<mcp::Stream> stream_;
    std::unique_ptr<Receiver> receiver_;

    bool datagram() const { return peer_.sin_family == AF_INET; }
    static Connection &self(SSL *ssl) { return *static_cast<Connection *>(SSL_get_app_data(ssl)); }
    bool cookie(int64_t window, unsigned char *out) {
        unsigned char data[14];
        memcpy(data, &peer_.sin_addr, 4);
        memcpy(data + 4, &peer_.sin_port, 2);
        memcpy(data + 6, &window, 8);
        unsigned n = 0;
        return HMAC(EVP_sha256(), cookieKey_.data(), cookieKey_.size(), data, sizeof(data), out, &n) &&
               n == 32;
    }
    bool drain() {
        auto *buf = SSL_get_wbio(ssl_.get());
        char data[16384];
        while (BIO_ctrl_pending(buf)) {
            int n = BIO_read(buf, data, sizeof(data));
            if (n <= 0)
                return false;
            if (datagram()) {
                if (n > int(Mtu) || hio_sendto(io_, data, n, reinterpret_cast<sockaddr *>(&peer_)) < 0)
                    return false;
            } else if (hio_write(io_, data, n) < 0)
                return false;
        }
        return true;
    }
    bool send(Bytes body) {
        ERR_clear_error();
        return SSL_write(ssl_.get(), body.data(), int(body.size())) == int(body.size()) && drain();
    }
    bool finishTls() {
        SSL_shutdown(ssl_.get());
        drain();
        return false;
    }
    bool pump() {
        // Bound work and pending writes per loop iteration. Revoke or unlink
        // interrupts an in-progress download before its next block is read.
        for (int i = 0; i < 2 && hio_write_bufsize(io_) < 128 * 1024; ++i) {
            auto &stream = *stream_;
            auto phone = store_.oauth.bearer(stream.bearer, unixTime());
            auto n = std::min<uint64_t>(stream.end - stream.offset, 96 * 1024);
            auto bytes = unbase64(mcp::read(store_, phone, stream.audio, stream.offset, n));
            if (bytes.size() != n || !send(bytes))
                return false;
            last_ = Clock::now();
            stream.offset += n;
            if (stream.offset == stream.end)
                return finishTls();
        }
        return true;
    }
    bool http(Bytes input) {
        try {
            if (!http_->feed(input))
                return true;
        } catch (const RequestError &) {
            http_->diagnose(store_, mcp::Response(400));
            send(mcp::Response(400).wire());
            return finishTls();
        }
        auto res = http_->dispatch(store_);
        http_->diagnose(store_, res);
        auto head = res.wire();
        if (head.size() > MaxResponse) {
            // A full list_recordings page can contain 65,535 uint32 offsets
            // twice (structuredContent and text). Only this HTTP connection
            // needs a larger write queue. Keep the Clip control limit intact.
            constexpr size_t MaxMcpResponse = 2 * 1024 * 1024;
            if (http_->target != "/mcp" || head.size() > MaxMcpResponse)
                return false;
            hio_set_max_write_bufsize(io_, MaxMcpResponse + 64 * 1024);
        }
        if (!send(head))
            return false;
        if (!res.stream)
            return finishTls();
        stream_ = std::move(res.stream);
        hio_read_stop(io_);
        return pump();
    }
    bool consume(Bytes input) {
        if (datagram()) {
            auto reply = receiver_->receive(input);
            if (!reply)
                return true;
            return send(*reply) && (*reply)[32] != Revoked && (*reply)[32] != Expired;
        }
        if (http_)
            return http(input);
        frame_.append(input);
        size_t pos = 0;
        while (frame_.size() - pos >= 4) {
            auto n = read32(Bytes(frame_).substr(pos, 4));
            if (!n || n > MaxRequest)
                return false;
            if (frame_.size() - pos - 4 < n)
                break;
            const auto request = Bytes(frame_).substr(pos + 4, n);
            const auto reply = phone_.id().empty()
                                   ? phone_.authenticate(request, SSL_get_certificate(ssl_.get()))
                                   : store_.command(request, phone_.id());
            auto body = reply.dump();
            if (body.size() > MaxResponse)
                return false;
            char size[4];
            put32(size, body.size());
            if (!send(std::string(size, 4) + body))
                return false;
            pos += 4 + n;
        }
        frame_.erase(0, pos);
        return true;
    }

  public:
    Connection(Store &store, hio_t *io, SSL_CTX *ctx, const std::string &key, sockaddr_in peer = {})
        : store_(store), io_(io), cookieKey_(key), peer_(peer), ssl_(SSL_new(ctx), SSL_free) {
        auto *ssl = ssl_.get();
        require(ssl);
        SSL_set_app_data(ssl, this);
        SSL_set0_rbio(ssl, BIO_new(BIO_s_mem()));
        SSL_set0_wbio(ssl, BIO_new(BIO_s_mem()));
        require(SSL_get_rbio(ssl) && SSL_get_wbio(ssl));
        BIO_set_mem_eof_return(SSL_get_rbio(ssl), -1);
        SSL_set_accept_state(ssl);
        if (datagram()) {
            SSL_set_options(ssl, SSL_OP_NO_QUERY_MTU);
            require(SSL_set_mtu(ssl, Mtu) > 0);
        }
    }
    static int generateCookie(SSL *ssl, unsigned char *out, unsigned *len) {
        *len = 32;
        return self(ssl).cookie(unixTime() / 30, out);
    }
    static int verifyCookie(SSL *ssl, const unsigned char *token, unsigned len) {
        unsigned char expected[32];
        if (len != sizeof(expected))
            return 0;
        auto window = unixTime() / 30;
        for (int i = 0; i <= 1; ++i)
            if (self(ssl).cookie(window - i, expected) && CRYPTO_memcmp(expected, token, len) == 0)
                return 1;
        return 0;
    }
    static unsigned psk(SSL *ssl, const char *identity, unsigned char *out, unsigned capacity) {
        try {
            if (!identity || capacity < 32 || !isHex(identity, 32))
                return 0;
            auto &conn = self(ssl);
            conn.handle_ = identity;
            auto key = conn.store_.psk(conn.handle_);
            if (key.size() != 32)
                return 0;
            memcpy(out, key.data(), key.size());
            OPENSSL_cleanse(key.data(), key.size());
            return 32;
        } catch (...) {
            return 0;
        }
    }
    bool acceptCookie(Bytes packet) {
        // Allocate no persistent peer slot for an unverified source address.
        auto *ssl = ssl_.get();
        std::unique_ptr<BIO_ADDR, decltype(&BIO_ADDR_free)> addr(BIO_ADDR_new(), BIO_ADDR_free);
        ERR_clear_error();
        if (!addr || BIO_write(SSL_get_rbio(ssl), packet.data(), packet.size()) != int(packet.size()))
            return false;
        int rc = DTLSv1_listen(ssl, addr.get());
        return drain() && rc > 0;
    }
    bool receive(Bytes data) {
        auto *ssl = ssl_.get();
        auto *input = SSL_get_rbio(ssl);
        if (!data.empty() && BIO_write(input, data.data(), data.size()) != int(data.size()))
            return false;
        if (BIO_ctrl_pending(input) > 128 * 1024)
            return false;
        if (!ready_) {
            ERR_clear_error();
            int rc = SSL_do_handshake(ssl);
            int err = rc == 1 ? SSL_ERROR_NONE : SSL_get_error(ssl, rc);
            if (!drain())
                return false;
            if (rc != 1)
                return err == SSL_ERROR_WANT_READ;
            if (datagram()) {
                if (handle_.empty() || SSL_get_extms_support(ssl) != 1)
                    return false;
                receiver_ = std::make_unique<Receiver>(store_, handle_);
            } else {
                const auto protocol = TcpTls::selected(ssl);
                if (protocol == TcpTls::Validation)
                    return finishTls();
                if (!store_.oauth.origin.empty() && (protocol.empty() || protocol == TcpTls::Web))
                    http_ = std::make_unique<mcp::Request>();
                else if (protocol != TcpTls::Control)
                    return false;
            }
            ready_ = true;
            last_ = Clock::now();
        }
        for (;;) {
            char clear[16384];
            ERR_clear_error();
            int count = SSL_read(ssl, clear, sizeof(clear));
            int err = count > 0 ? SSL_ERROR_NONE : SSL_get_error(ssl, count);
            if (!drain())
                return false;
            if (count <= 0)
                return err == SSL_ERROR_WANT_READ;
            last_ = Clock::now();
            if (!consume(Bytes(clear, count)))
                return false;
        }
    }
    bool tick(Clock::time_point now) {
        if (!ready_ && now - started_ > (datagram() ? 12s : 6s))
            return false;
        if (now - last_ > 45s || now - started_ > 30min)
            return false;
        if (http_ && !stream_ && now - started_ > 15s)
            return false;
        if (stream_) {
            try {
                return pump();
            } catch (...) {
                return false;
            }
        }
        if (datagram() && !ready_) {
            ERR_clear_error();
            if (DTLSv1_handle_timeout(ssl_.get()) < 0 || !drain())
                return false;
        }
        return true;
    }
};

class Server {
    Store &store_;
    const volatile std::sig_atomic_t &stopping_;
    const std::string cookieKey_ = randomBytes(32);
    TcpTls tls_;
    Context dtls_{SSL_CTX_new(DTLS_server_method()), SSL_CTX_free};
    std::map<hio_t *, std::unique_ptr<Connection>> controls_;
    std::map<uint64_t, std::unique_ptr<Connection>> uploads_;
    hloop_t *loop_ = nullptr;
    Clock::time_point nextSweep_{};

    static Server &owner(hio_t *io) { return *static_cast<Server *>(hevent_userdata(io)); }
    static void closeTcp(hio_t *io) { owner(io).controls_.erase(io); }
    static void acceptTcp(hio_t *io) {
        auto &s = owner(io);
        try {
            if (s.controls_.size() < 64) {
                auto c = std::make_unique<Connection>(s.store_, io, s.tls_.get(), s.cookieKey_);
                s.controls_.emplace(io, std::move(c));
                hio_set_max_write_bufsize(io, 512 * 1024);
                hio_setcb_close(io, closeTcp);
                hio_setcb_read(io, readTcp);
                if (hio_read(io) == 0)
                    return;
            }
        } catch (...) {
        }
        hio_close(io);
    }
    static void readTcp(hio_t *io, void *data, int count) {
        try {
            if (count > 0 &&
                owner(io).controls_.at(io)->receive(Bytes(static_cast<char *>(data), count)))
                return;
        } catch (...) {
        }
        hio_read_stop(io);
        hio_close(io);
    }
    static void readUdp(hio_t *io, void *data, int count) {
        if (count < 13 || count > int(Mtu))
            return;
        auto &s = owner(io);
        const auto addr = *reinterpret_cast<sockaddr_in *>(hio_peeraddr(io));
        uint64_t key = (uint64_t(addr.sin_addr.s_addr) << 16) | addr.sin_port;
        Bytes packet(static_cast<char *>(data), count);
        try {
            auto it = s.uploads_.find(key);
            if (it == s.uploads_.end()) {
                if (count < 60 || packet[0] != 22 || packet[13] != 1 || s.uploads_.size() >= 32)
                    return;
                auto c = std::make_unique<Connection>(s.store_, io, s.dtls_.get(), s.cookieKey_, addr);
                if (!c->acceptCookie(packet))
                    return;
                it = s.uploads_.emplace(key, std::move(c)).first;
                packet = {}; // DTLSv1_listen retained the verified ClientHello.
            }
            if (it->second->receive(packet))
                return;
        } catch (...) {
        }
        s.uploads_.erase(key);
    }
    static void tick(htimer_t *timer) {
        auto &s = *static_cast<Server *>(hevent_userdata(timer));
        if (s.stopping_) {
            hloop_stop(s.loop_);
            return;
        }
        const auto now = Clock::now();
        if (now >= s.nextSweep_) {
            s.nextSweep_ = now + std::chrono::minutes(1);
            try {
                LiveRecording::purge(s.store_);
            } catch (const std::exception &) {
                // Transient cleanup failures must not interrupt the event loop.
            }
        }
        for (auto it = s.controls_.begin(); it != s.controls_.end();) {
            // Closing a TCP socket may synchronously erase its connection.
            auto cur = it++;
            if (!cur->second->tick(now))
                hio_close(cur->first);
        }
        std::erase_if(s.uploads_, [&](const auto &item) { return !item.second->tick(now); });
    }

  public:
    Server(Store &store, const volatile std::sig_atomic_t &stopping)
        : store_(store), stopping_(stopping), tls_(store.config, store.oauth.authority) {
        auto *d = dtls_.get();
        require(d != nullptr);
        SSL_CTX_set_options(d, SSL_OP_NO_TICKET | SSL_OP_NO_COMPRESSION | SSL_OP_NO_RENEGOTIATION);
        SSL_CTX_set_session_cache_mode(d, SSL_SESS_CACHE_OFF);
        require(SSL_CTX_set_min_proto_version(d, DTLS1_2_VERSION) &&
                SSL_CTX_set_max_proto_version(d, DTLS1_2_VERSION) &&
                SSL_CTX_set_cipher_list(d, "PSK-AES128-CCM") == 1);
        SSL_CTX_set_psk_server_callback(d, Connection::psk);
        SSL_CTX_set_cookie_generate_cb(d, Connection::generateCookie);
        SSL_CTX_set_cookie_verify_cb(d, Connection::verifyCookie);
    }
    ~Server() {
        if (loop_)
            hloop_free(&loop_);
    }
    void run() {
        const auto &cfg = store_.config;
        loop_ = hloop_new(0);
        require(loop_);
        auto *tcp = hloop_create_tcp_server(loop_, cfg.tlsHost.c_str(), cfg.tlsPort, acceptTcp);
        auto *udp = hloop_create_udp_server(loop_, cfg.udpHost.c_str(), cfg.port);
        auto *timer = htimer_add(loop_, tick, 100, INFINITE);
        require(tcp && udp && timer);
        hevent_set_userdata(tcp, this);
        hevent_set_userdata(udp, this);
        hevent_set_userdata(timer, this);
        hio_setcb_read(udp, readUdp);
        hio_set_max_write_bufsize(udp, 1024 * 1024);
        require(hio_read(udp) == 0);
        tls_.startRenewal();
        require(hloop_run(loop_) == 0);
    }
};
} // namespace

void serve(Store &store, const volatile std::sig_atomic_t &stopping) {
    hlog_disable();
    Server(store, stopping).run();
}
} // namespace clip
