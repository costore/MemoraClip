// SPDX-License-Identifier: Apache-2.0
#include "network/tcp_tls.h"

#include <arpa/inet.h>
#include <cstring>
#include <filesystem>
#include <openssl/x509v3.h>
#include <sys/stat.h>
#include <unistd.h>

namespace clip {
namespace {
void load(SSL_CTX *ctx, const std::string &chain, const std::string &key) {
    require(SSL_CTX_use_certificate_chain_file(ctx, chain.c_str()) == 1 &&
            SSL_CTX_use_PrivateKey_file(ctx, key.c_str(), SSL_FILETYPE_PEM) == 1 &&
            SSL_CTX_check_private_key(ctx) == 1);
}

// The ALPN vector consists of nonempty, length-prefixed protocol names.
bool next(const unsigned char *&in, size_t &length, Bytes &name) {
    if (length < 2 || !*in || *in >= length)
        return false;
    name = Bytes(reinterpret_cast<const char *>(in + 1), *in);
    length -= name.size() + 1;
    in += name.size() + 1;
    return true;
}
} // namespace

TcpTls::Context TcpTls::context() {
    Context ctx(SSL_CTX_new(TLS_server_method()), SSL_CTX_free);
    require(ctx && SSL_CTX_set_min_proto_version(ctx.get(), TLS1_2_VERSION));
    SSL_CTX_set_options(ctx.get(),
                        SSL_OP_NO_TICKET | SSL_OP_NO_COMPRESSION | SSL_OP_NO_RENEGOTIATION);
    SSL_CTX_set_session_cache_mode(ctx.get(), SSL_SESS_CACHE_OFF);
    SSL_CTX_set_alpn_select_cb(ctx.get(), negotiate, this);
    return ctx;
}

TcpTls::TcpTls(const Settings &config, Bytes authority) : ip_(config.server) {
    phone_ = context();
    // One certificate for both public protocols. The standalone test
    // listener uses its own chain only when there is no public service.
    if (config.mcpOrigin.empty())
        load(phone_.get(), config.cert, config.tlsKey);
    SSL_CTX_set_client_hello_cb(phone_.get(), clientHello, this);
    if (!config.mcpOrigin.empty()) {
        web_ = context();
        const std::string host(authority.substr(0, authority.find(':')));
        if (!config.renewal.state.empty()) {
            renewal_ = std::make_unique<certificates::Renewal>(config, host);
            SSL_CTX_set_cert_cb(phone_.get(), serviceCertificate, this);
            SSL_CTX_set_cert_cb(web_.get(), serviceCertificate, this);
        } else {
            load(phone_.get(), config.mcpCert, config.mcpKey);
            load(web_.get(), config.mcpCert, config.mcpKey);
            auto *cert = SSL_CTX_get0_certificate(web_.get());
            in_addr ip{};
            if (inet_pton(AF_INET, host.c_str(), &ip) == 1) {
                require(X509_check_ip_asc(cert, host.c_str(), 0) == 1);
            } else {
                require(X509_check_host(cert, host.c_str(), host.size(),
                                        X509_CHECK_FLAG_NO_PARTIAL_WILDCARDS, nullptr) == 1);
            }
        }
    }

    // RFC 8738 uses the reverse DNS name as SNI and the IP itself in the SAN.
    if (!ip_.starts_with("id:")) {
        unsigned char address[4];
        require(inet_pton(AF_INET, ip_.c_str(), address) == 1);
        for (int i = 3; i >= 0; --i)
            reverse_ += std::to_string(address[i]) + ".";
        reverse_ += "in-addr.arpa";
    }
    proofFile_ = std::filesystem::path(config.tlsKey).parent_path() / "mcp-alpn.pem";
    proof_ = context();
    SSL_CTX_set_cert_cb(proof_.get(), proofCertificate, this);
}

int TcpTls::clientHello(SSL *ssl, int *alert, void *opaque) {
    auto &self = *static_cast<TcpTls *>(opaque);
    const unsigned char *ext = nullptr;
    size_t len = 0;
    auto *target = self.web_.get();
    *alert = SSL_AD_DECODE_ERROR;
    if (SSL_client_hello_get0_ext(ssl, TLSEXT_TYPE_application_layer_protocol_negotiation, &ext,
                                  &len)) {
        if (len < 3 || size_t(ext[0] * 256 + ext[1]) != len - 2)
            return SSL_CLIENT_HELLO_ERROR;
        ext += 2;
        len -= 2;
        const auto total = len;
        while (len) {
            Bytes name;
            if (!next(ext, len, name))
                return SSL_CLIENT_HELLO_ERROR;
            if (name == Control)
                target = self.phone_.get();
            if (name == Validation) {
                // ACME validation never negotiates a fallback protocol.
                if (name.size() + 1 != total)
                    return SSL_CLIENT_HELLO_ERROR;
                target = self.proof_.get();
            }
        }
    }
    if (!target || target == self.phone_.get())
        return SSL_CLIENT_HELLO_SUCCESS;
    *alert = SSL_AD_INTERNAL_ERROR;
    return SSL_set_SSL_CTX(ssl, target) ? SSL_CLIENT_HELLO_SUCCESS : SSL_CLIENT_HELLO_ERROR;
}

int TcpTls::negotiate(SSL *ssl, const unsigned char **out, unsigned char *len,
                      const unsigned char *in, unsigned inlen, void *opaque) {
    auto &self = *static_cast<TcpTls *>(opaque);
    auto *ctx = SSL_get_SSL_CTX(ssl);
    const auto wanted = ctx == self.phone_.get() ? Control
                        : ctx == self.web_.get() ? Web
                                                 : Validation;
    size_t left = inlen;
    Bytes protocol;
    while (next(in, left, protocol)) {
        if (protocol == wanted) {
            *out = reinterpret_cast<const unsigned char *>(protocol.data());
            *len = static_cast<unsigned char>(protocol.size());
            return SSL_TLSEXT_ERR_OK;
        }
    }
    return SSL_TLSEXT_ERR_ALERT_FATAL;
}

void TcpTls::startRenewal() {
    if (renewal_)
        renewal_->start();
}

int TcpTls::serviceCertificate(SSL *ssl, void *opaque) {
    return static_cast<TcpTls *>(opaque)->renewal_->serve(ssl);
}

int TcpTls::proofCertificate(SSL *ssl, void *opaque) {
    const auto &self = *static_cast<TcpTls *>(opaque);
    const auto *name = SSL_get_servername(ssl, TLSEXT_NAMETYPE_host_name);
    if (self.renewal_)
        return self.renewal_->prove(ssl, name);
    const auto *path = self.proofFile_.c_str();
    struct stat st{};
    // The deployment client atomically publishes one disposable leaf/key pair
    // for this order only. Never borrow the active service identity.
    if (!name || !*name || lstat(path, &st) || !S_ISREG(st.st_mode) ||
        st.st_uid != geteuid() || (st.st_mode & 0077) || st.st_size > 16384 ||
        SSL_use_certificate_file(ssl, path, SSL_FILETYPE_PEM) != 1 ||
        SSL_use_PrivateKey_file(ssl, path, SSL_FILETYPE_PEM) != 1 || SSL_check_private_key(ssl) != 1)
        return 0;
    auto *cert = SSL_get_certificate(ssl);
    // The operator installs one short-lived ACME proof at a time. Do not
    // serve an ordinary certificate, a wildcard or a different identifier.
    std::unique_ptr<ASN1_OBJECT, decltype(&ASN1_OBJECT_free)> oid(
        OBJ_txt2obj("1.3.6.1.5.5.7.1.31", 1), ASN1_OBJECT_free);
    const int index = oid ? X509_get_ext_by_OBJ(cert, oid.get(), -1) : -1;
    auto *ext = index >= 0 ? X509_get_ext(cert, index) : nullptr;
    if (!ext || !X509_EXTENSION_get_critical(ext) ||
        X509_cmp_current_time(X509_get0_notBefore(cert)) >= 0 ||
        X509_cmp_current_time(X509_get0_notAfter(cert)) <= 0)
        return 0;
    auto *data = X509_EXTENSION_get_data(ext);
    if (!data || ASN1_STRING_length(data) != 34 || ASN1_STRING_get0_data(data)[0] != 4 ||
        ASN1_STRING_get0_data(data)[1] != 32)
        return 0;
    std::unique_ptr<GENERAL_NAMES, decltype(&GENERAL_NAMES_free)> names(
        static_cast<GENERAL_NAMES *>(X509_get_ext_d2i(cert, NID_subject_alt_name, nullptr, nullptr)),
        GENERAL_NAMES_free);
    if (!names || sk_GENERAL_NAME_num(names.get()) != 1)
        return 0;
    const auto *san = sk_GENERAL_NAME_value(names.get(), 0);
    if (san->type == GEN_IPADD)
        return name == self.reverse_ && X509_check_ip_asc(cert, self.ip_.c_str(), 0) == 1;
    // A leading dot has special suffix-matching semantics in X509_check_host.
    return san->type == GEN_DNS && name[0] != '.' && !std::strchr(name, '*') &&
           X509_check_host(cert, name, 0, X509_CHECK_FLAG_NO_WILDCARDS | X509_CHECK_FLAG_NEVER_CHECK_SUBJECT,
                           nullptr) == 1;
}

Bytes TcpTls::selected(SSL *ssl) {
    const unsigned char *proto = nullptr;
    unsigned length = 0;
    SSL_get0_alpn_selected(ssl, &proto, &length);
    return length ? Bytes(reinterpret_cast<const char *>(proto), length) : Bytes{};
}
} // namespace clip
