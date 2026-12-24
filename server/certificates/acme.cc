// SPDX-License-Identifier: Apache-2.0
#include "certificates/acme.h"

#include <algorithm>
#include <chrono>
#include <curl/curl.h>
#include <strings.h>

namespace clip::certificates {
namespace {
using Clock = std::chrono::steady_clock;
constexpr Bytes Alphabet = "ABCDEFGHIJKLMNOPQRSTUVWXYZabcdefghijklmnopqrstuvwxyz0123456789-_";

struct Response {
    long status = 0;
    std::string body, location, nonce, type;
    int64_t retry = 0;
};

size_t append(char *ptr, size_t size, size_t n, void *data) noexcept {
    auto &body = *static_cast<std::string *>(data);
    if (size * n > 128 * 1024 - body.size())
        return 0;
    try {
        body.append(ptr, size * n);
        return size * n;
    } catch (...) {
        return 0;
    }
}

size_t header(char *ptr, size_t size, size_t n, void *data) noexcept {
    auto &reply = *static_cast<Response *>(data);
    const Bytes line(ptr, size * n);
    const auto pos = line.find(':');
    if (pos == Bytes::npos)
        return line.size();
    if (line.size() > 8192)
        return 0;
    auto match = [&](Bytes name) {
        return name.size() == pos && strncasecmp(ptr, name.data(), pos) == 0;
    };
    try {
        auto value = line.substr(pos + 1);
        auto first = value.find_first_not_of(" \t\r\n");
        if (first == Bytes::npos)
            return line.size();
        value = value.substr(first, value.find_last_not_of(" \t\r\n") - first + 1);
        if (match("Replay-Nonce"))
            reply.nonce = value;
        else if (match("Location"))
            reply.location = value;
        else if (match("Content-Type"))
            reply.type = value.substr(0, value.find(';'));
        return line.size();
    } catch (...) {
        return 0;
    }
}

int progress(void *data, curl_off_t, curl_off_t, curl_off_t, curl_off_t) {
    return static_cast<const std::atomic_bool *>(data)->load() ? 1 : 0;
}

class Session {
    Issuer &issuer_;
    EVP_PKEY *account_;
    const std::string origin_;
    const Clock::time_point until_ = Clock::now() + std::chrono::minutes(4);
    std::string nonceUrl_, nonce_, kid_;
    const Json jwk_;

    Response send(const std::string &url, const std::string &data = {}, bool head = false) {
        require(!issuer_.stopping && Clock::now() < until_);
        checkUrl(url);
        Response reply;
        std::unique_ptr<CURL, decltype(&curl_easy_cleanup)> easy(curl_easy_init(),
                                                                 curl_easy_cleanup);
        auto *curl = easy.get();
        require(curl != nullptr);
        const auto set = [&](CURLoption option, auto value) {
            require(curl_easy_setopt(curl, option, value) == CURLE_OK);
        };
        set(CURLOPT_URL, url.c_str());
        set(CURLOPT_CAINFO, issuer_.config.roots.c_str());
        set(CURLOPT_SSL_VERIFYPEER, 1L);
        set(CURLOPT_SSL_VERIFYHOST, 2L);
        set(CURLOPT_FOLLOWLOCATION, 0L);
        set(CURLOPT_PROXY, "");
        set(CURLOPT_NOSIGNAL, 1L);
        set(CURLOPT_TIMEOUT, 20L);
        set(CURLOPT_CONNECTTIMEOUT, 8L);
        set(CURLOPT_USERAGENT, "Clip-server/1 (ACME renewal)");
        set(CURLOPT_WRITEFUNCTION, append);
        set(CURLOPT_WRITEDATA, &reply.body);
        set(CURLOPT_HEADERFUNCTION, header);
        set(CURLOPT_HEADERDATA, &reply);
        set(CURLOPT_XFERINFOFUNCTION, progress);
        set(CURLOPT_XFERINFODATA, &issuer_.stopping);
        set(CURLOPT_NOPROGRESS, 0L);
        std::unique_ptr<curl_slist, decltype(&curl_slist_free_all)> headers(
            curl_slist_append(nullptr, "Content-Type: application/jose+json"), curl_slist_free_all);
        if (head) {
            set(CURLOPT_NOBODY, 1L);
        } else if (!data.empty()) {
            require(headers != nullptr);
            set(CURLOPT_HTTPHEADER, headers.get());
            set(CURLOPT_POSTFIELDS, data.c_str());
            set(CURLOPT_POSTFIELDSIZE, static_cast<long>(data.size()));
        }
        curl_off_t delay = 0;
        require(curl_easy_perform(curl) == CURLE_OK &&
                curl_easy_getinfo(curl, CURLINFO_RESPONSE_CODE, &reply.status) == CURLE_OK &&
                curl_easy_getinfo(curl, CURLINFO_RETRY_AFTER, &delay) == CURLE_OK);
        reply.retry = std::clamp<int64_t>(delay, 0, 7 * 86400);
        if (reply.status >= 400)
            issuer_.retryAfter = std::max(issuer_.retryAfter, reply.retry);
        if (!reply.nonce.empty()) {
            require(reply.nonce.size() <= 512 &&
                    reply.nonce.find_first_not_of(Alphabet) == Bytes::npos);
            nonce_ = reply.nonce;
        }
        return reply;
    }

    // Only sign requests to the configured CA, including all server-supplied
    // order, challenge, finalize, account and certificate URLs.
    void checkUrl(Bytes url) const {
        require(
            url.starts_with(origin_) && url.size() > origin_.size() && url.size() <= 2048 &&
            url.find_first_of("\\#") == Bytes::npos &&
            std::all_of(url.begin(), url.end(), [](unsigned char c) { return c > 32 && c < 127; }));
    }

    Response post(const std::string &url, const std::string &body = "") {
        checkUrl(url);
        for (int attempt = 0; attempt < 2; ++attempt) {
            if (nonce_.empty()) {
                auto fresh = send(nonceUrl_, {}, true);
                require((fresh.status == 200 || fresh.status == 204) && !nonce_.empty());
            }
            Json hdr{{"alg", "ES256"}, {"url", url}, {"nonce", nonce_}};
            nonce_.clear();
            if (kid_.empty())
                hdr["jwk"] = jwk_;
            else
                hdr["kid"] = kid_;
            auto meta = url64(hdr.dump());
            auto payload = url64(body);
            const Json jws{{"protected", meta},
                           {"payload", payload},
                           {"signature", sign(account_, meta + "." + payload)}};
            auto reply = send(url, jws.dump());
            if (reply.status == 200 || reply.status == 201)
                return reply;
            require(reply.status == 400 && !reply.nonce.empty() &&
                    parseJson(reply.body).at("type") == "urn:ietf:params:acme:error:badNonce");
        }
        throw RequestError("bad_nonce");
    }

    void pause(const Response &reply) {
        if (reply.retry > 30) {
            issuer_.retryAfter = reply.retry;
            throw RequestError("retry_later");
        }
        issuer_.wait(static_cast<int>(std::max<int64_t>(1, reply.retry)));
    }

    void authorize(const std::string &url, const Json &identifier) {
        issuer_.stage = "authorization";
        auto reply = post(url);
        Json authz = parseJson(reply.body);
        require(authz.at("identifier") == identifier && !authz.value("wildcard", false));
        if (authz.at("status") == "valid")
            return; // An existing, still-valid authorization may be reused.
        require(authz.at("status") == "pending");
        for (auto &challenge : authz.at("challenges")) {
            if (challenge.at("type") != "tls-alpn-01")
                continue;
            const auto token = challenge.at("token").get<std::string>();
            const auto endpoint = challenge.at("url").get<std::string>();
            checkUrl(endpoint);
            require(token.size() >= 22 && token.size() <= 256 &&
                    token.find_first_not_of(Alphabet) == Bytes::npos);
            issuer_.stage = "tls-alpn-01";
            issuer_.challenge(proof(issuer_.host, token + "." + thumbprint(jwk_)));
            reply = post(endpoint, "{}");
            for (;;) {
                if (reply.retry)
                    pause(reply);
                reply = post(url);
                auto state = parseJson(reply.body);
                require(state.at("identifier") == identifier && !state.value("wildcard", false));
                if (state.at("status") == "valid") {
                    issuer_.challenge({});
                    return;
                }
                require(state.at("status") == "pending");
                if (!reply.retry)
                    pause(reply);
            }
        }
        throw RequestError("missing_challenge");
    }

  public:
    Session(Issuer &issuer, EVP_PKEY *account)
        : issuer_(issuer), account_(account),
          origin_(issuer.config.directory.substr(0, issuer.config.directory.find('/', 8) + 1)),
          jwk_(accountJwk(account)) {
        require(origin_.starts_with("https://") && origin_.size() > 9);
    }

    std::string run(EVP_PKEY *leaf) {
        auto response = send(issuer_.config.directory);
        require(response.status == 200);
        const auto directory = parseJson(response.body);
        nonceUrl_ = directory.at("newNonce");
        issuer_.stage = "existing account";
        const auto account = post(directory.at("newAccount"), R"({"onlyReturnExisting":true})");
        require(account.status == 200 && parseJson(account.body).at("status") == "valid");
        checkUrl(account.location);
        kid_ = account.location;
        issuer_.stage = "order";
        const Json identifier{{"type", "dns"}, {"value", issuer_.host}};
        const auto identifiers = Json::array({identifier});
        response = post(directory.at("newOrder"), Json{{"identifiers", identifiers}}.dump());
        require(response.status == 201);
        const std::string url = response.location;
        checkUrl(url);
        auto order = parseJson(response.body);
        require(order.at("identifiers") == identifiers);
        const std::string finalize = order.at("finalize");
        checkUrl(finalize);
        if (order.at("status") == "pending") {
            const auto &authorizations = order.at("authorizations");
            require(authorizations.is_array() && authorizations.size() == 1);
            authorize(authorizations.at(0), identifier);
            response = post(url);
        }
        issuer_.stage = "finalize";
        bool submitted = false;
        for (;;) {
            order = parseJson(response.body);
            require(order.at("identifiers") == identifiers && order.at("finalize") == finalize);
            auto state = order.at("status");
            if (state == "valid" && submitted) {
                issuer_.stage = "certificate";
                auto reply = post(order.at("certificate"));
                require(reply.status == 200 && reply.type == "application/pem-certificate-chain");
                return reply.body;
            }
            if (state == "ready" && !submitted) {
                response = post(finalize, Json{{"csr", request(leaf, issuer_.host)}}.dump());
                submitted = true;
                continue;
            }
            require((!submitted && state == "pending") || (submitted && state == "processing"));
            pause(response);
            response = post(url);
        }
    }
};
} // namespace

std::string Issuer::issue(EVP_PKEY *account, EVP_PKEY *leaf) {
    struct Reset {
        Issuer &issuer;
        ~Reset() { issuer.challenge({}); }
    } reset{*this};
    return Session(*this, account).run(leaf);
}
} // namespace clip::certificates
