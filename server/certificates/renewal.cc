// SPDX-License-Identifier: Apache-2.0
#include "certificates/renewal.h"
#include "certificates/acme.h"

#include <algorithm>
#include <cerrno>
#include <chrono>
#include <cstdio>
#include <curl/curl.h>
#include <fcntl.h>
#include <filesystem>
#include <openssl/err.h>
#include <sstream>
#include <sys/stat.h>
#include <unistd.h>

namespace clip::certificates {
namespace {
namespace fs = std::filesystem;

void check(const fs::path &path, bool directory = false) {
    struct stat st{};
    require(lstat(path.c_str(), &st) == 0 && st.st_uid == geteuid() && !(st.st_mode & 0077) &&
            (directory ? S_ISDIR(st.st_mode) : S_ISREG(st.st_mode)));
}

std::string privateFile(const fs::path &path) {
    check(path);
    return readPrivate(path, 128 * 1024, true);
}

// A restart can see the previous complete pair or the next complete pair.
// Never write through a link or truncate the active credential in place.
void save(const fs::path &path, Bytes contents) {
    auto temp = path.string() + "." + hex(randomBytes(10));
    int fd = open(temp.c_str(), O_WRONLY | O_CREAT | O_EXCL | O_CLOEXEC | O_NOFOLLOW, 0600);
    require(fd >= 0);
    try {
        while (!contents.empty()) {
            auto n = write(fd, contents.data(), contents.size());
            if (n == -1 && errno == EINTR)
                continue;
            require(n > 0);
            contents.remove_prefix(n);
        }
        require(fsync(fd) == 0);
        int result = close(fd);
        fd = -1;
        require(result == 0 && rename(temp.c_str(), path.c_str()) == 0);
    } catch (...) {
        if (fd != -1)
            close(fd);
        unlink(temp.c_str());
        throw;
    }
    int dir = open(path.parent_path().c_str(), O_RDONLY | O_CLOEXEC | O_DIRECTORY | O_NOFOLLOW);
    if (dir < 0 || fsync(dir) != 0)
        std::fputs("certificate: could not sync certificate directory\n", stderr);
    if (dir >= 0)
        close(dir);
}

Identity cached(const std::string &host, const std::string &roots, Bytes data) {
    const auto split = data.find("-----BEGIN PRIVATE KEY-----");
    require(split != Bytes::npos);
    return validate(host, roots, data.substr(0, split), loadKey(data.substr(split)).get(), true);
}

struct Retry {
    int64_t after = 0;
    unsigned failures = 0;
};

Retry previousRetry(const fs::path &file, int64_t expires) {
    try {
        if (!fs::exists(file))
            return {};
        std::istringstream input(privateFile(file));
        int64_t prior;
        Retry retry;
        if ((input >> prior >> retry.after >> retry.failures) && prior == expires &&
            retry.failures <= 10 && retry.after <= unixTime() + 7 * 86400)
            return retry;
    } catch (...) {
        std::fputs("certificate: could not read prior retry time\n", stderr);
    }
    return {};
}

void remember(const fs::path &file, int64_t expires, Retry retry) {
    save(file, std::to_string(expires) + " " + std::to_string(retry.after) + " " +
                   std::to_string(retry.failures) + "\n");
}
} // namespace

Renewal::Renewal(const Settings &config, std::string host)
    : config_(config.renewal), host_(std::move(host)) {
    require(config.mcpOrigin == "https://" + host_ &&
            host_.find_first_not_of("0123456789.") != std::string::npos);
    check(config_.state, true);
    require(access(config_.state.c_str(), W_OK | X_OK) == 0);
    // Fail the deployment preflight if the mounted account is missing or invalid.
    accountJwk(loadKey(privateFile(config_.account)).get());
    auto current = fs::path(config_.state) / "current.pem";
    if (fs::exists(current)) {
        try {
            active_ = cached(host_, config_.roots, privateFile(current));
        } catch (...) {
            ERR_clear_error();
            std::fputs("certificate: rejected saved bundle, checking bootstrap\n", stderr);
        }
    }
    try {
        auto key = loadKey(privateFile(config.mcpKey));
        auto boot = validate(host_, config_.roots, readPrivate(config.mcpCert, 128 * 1024, true),
                             key.get(), true);
        if (!active_.chain || boot.expires > active_.expires)
            active_ = std::move(boot);
    } catch (...) {
        if (!active_.chain)
            throw;
        ERR_clear_error();
        std::fputs("certificate: bootstrap unavailable, using saved bundle\n", stderr);
    }
}

Renewal::~Renewal() {
    {
        std::lock_guard lock(mutex_);
        stopping_ = true;
    }
    cv_.notify_all();
    if (worker_.joinable())
        worker_.join();
}

void Renewal::start() {
    static const auto initialized = curl_global_init(CURL_GLOBAL_DEFAULT);
    require(initialized == CURLE_OK && !worker_.joinable());
    std::fprintf(stderr, "certificate: auto renewal enabled for %s, expires=%lld renew_at=%lld\n",
                 host_.c_str(), static_cast<long long>(active_.expires),
                 static_cast<long long>(active_.renewAt()));
    worker_ = std::thread([this] { run(); });
}

int Renewal::serve(SSL *ssl) const {
    return install(ssl, std::atomic_load(&active_.chain));
}

int Renewal::prove(SSL *ssl, const char *name) const {
    if (!name || name != host_)
        return 0;
    auto snapshot = std::atomic_load(&proof_);
    if (!snapshot ||
        X509_cmp_current_time(X509_get0_notAfter(SSL_CTX_get0_certificate(snapshot.get()))) <= 0)
        return 0;
    return install(ssl, snapshot);
}

bool Renewal::wait(int64_t seconds) {
    std::unique_lock lock(mutex_);
    return cv_.wait_for(lock, std::chrono::seconds(seconds), [this] { return stopping_.load(); });
}

void Renewal::run() {
    const auto state = fs::path(config_.state);
    const auto retryFile = state / "retry";
    auto retry = previousRetry(retryFile, active_.expires);
    while (!stopping_) {
        const auto left = std::max(active_.renewAt(), retry.after) - unixTime();
        if (left > 0) {
            wait(std::min<int64_t>(left, 6 * 3600));
            continue;
        }
        Issuer issuer{config_, host_, stopping_,
                      [&](Chain proof) { std::atomic_store(&proof_, std::move(proof)); },
                      [&](int seconds) { require(!wait(seconds)); }};
        issuer.stage = "preflight";
        try {
            // Restarting during an order must not cause an immediate order loop.
            remember(retryFile, active_.expires, {unixTime() + 300, retry.failures});
            auto account = loadKey(privateFile(config_.account));
            auto leaf = newKey();
            auto chain = issuer.issue(account.get(), leaf.get());
            issuer.stage = "validation";
            std::string bundle = chain + "\n" + exportKey(leaf.get());
            auto next = cached(host_, config_.roots, bundle);
            require(next.expires > active_.expires && next.renewAt() > unixTime() &&
                    next.expires > unixTime() + 3600 && !stopping_);
            issuer.stage = "storage";
            save(state / "current.pem", bundle);
            // All new handshakes see the same complete chain and key. OpenSSL
            // holds its own references for connections already in progress.
            active_.starts = next.starts;
            active_.expires = next.expires;
            std::atomic_store(&active_.chain, std::move(next.chain));
            retry = {};
            unlink(retryFile.c_str());
            std::fprintf(stderr, "certificate: renewed %s, expires=%lld renew_at=%lld\n",
                         host_.c_str(), static_cast<long long>(active_.expires),
                         static_cast<long long>(active_.renewAt()));
        } catch (...) {
            ERR_clear_error();
            if (stopping_)
                return;
            constexpr int delays[]{300, 900, 3600, 10800, 21600};
            const int64_t backoff = delays[std::min(retry.failures, 4u)];
            int64_t delay = std::max(backoff, issuer.retryAfter);
            retry = {unixTime() + delay, std::min(retry.failures + 1, 10u)};
            try {
                remember(retryFile, active_.expires, retry);
            } catch (...) {
                std::fputs("certificate: cannot persist retry time\n", stderr);
            }
            // No ACME response bodies, authorization tokens, URLs or private material.
            std::fprintf(stderr,
                         "certificate: %s failed, keeping current certificate, retry in %lld s\n",
                         issuer.stage, static_cast<long long>(delay));
        }
    }
}
} // namespace clip::certificates
