// SPDX-License-Identifier: Apache-2.0
#include "mcp/oauth.h"
#include "control/store.h"

#include <algorithm>
#include <charconv>
#include <filesystem>
#include <openssl/crypto.h>
#include <openssl/evp.h>

namespace clip::mcp {
namespace {
constexpr Bytes Families = "mcp-family-v1", ByPhone = "mcp-by-phone-v1";
constexpr int AccessSeconds = 3600, Lifetime = 30 * 86400;
constexpr Bytes UrlChars = "ABCDEFGHIJKLMNOPQRSTUVWXYZabcdefghijklmnopqrstuvwxyz0123456789-_";
constexpr Bytes VerifierChars = "ABCDEFGHIJKLMNOPQRSTUVWXYZabcdefghijklmnopqrstuvwxyz0123456789-._~";

// ChatGPT assigns a per-plugin callback for manually configured clients.
// Only the operator can register its ID. Never learn it from a request.
std::string pluginRedirect(const Settings &config) {
    if (config.mcpOrigin.empty() || config.mcpKey.empty())
        return {};
    const auto file = std::filesystem::path(config.mcpKey).parent_path() / "chatgpt-callback-id";
    if (!std::filesystem::exists(file))
        return {};
    auto id = readPrivate(file.string(), 129, true);
    if (id.back() == '\n')
        id.pop_back();
    require(!id.empty() && id.size() <= 128 && id.find_first_not_of(UrlChars) == std::string::npos,
            "invalid ChatGPT callback ID");
    return "https://chatgpt.com/connector/oauth/" + id;
}

const std::string &get(const Params &params, Bytes key) {
    const auto it = params.find(key);
    require(it != params.end() && !it->second.empty());
    return it->second;
}

bool match(Bytes a, Bytes b) {
    return a.size() == b.size() && CRYPTO_memcmp(a.data(), b.data(), a.size()) == 0;
}

std::string pkce(const std::string &verifier) {
    require(verifier.size() >= 43 && verifier.size() <= 128 &&
                verifier.find_first_not_of(VerifierChars) == Bytes::npos,
            "invalid_grant");
    unsigned char digest[32];
    require(EVP_Digest(verifier.data(), verifier.size(), digest, nullptr, EVP_sha256(), nullptr) == 1);
    auto encoded = base64(Bytes(reinterpret_cast<char *>(digest), sizeof(digest)));
    std::replace(encoded.begin(), encoded.end(), '+', '-');
    std::replace(encoded.begin(), encoded.end(), '/', '_');
    encoded.resize(43);
    return encoded;
}

std::string parseAuthority(Bytes origin) {
    if (origin.empty())
        return {};
    require(origin.starts_with("https://") && origin.size() <= 267);
    const auto authority = origin.substr(8);
    auto host = authority;
    if (const auto colon = authority.find(':'); colon != Bytes::npos) {
        host = authority.substr(0, colon);
        auto port = authority.substr(colon + 1);
        unsigned parsed = 0;
        auto [end, error] = std::from_chars(port.data(), port.data() + port.size(), parsed);
        require(error == std::errc{} && end == port.data() + port.size() && parsed > 0 &&
                parsed <= 65535 && port.front() != '0');
    }
    require(!host.empty() && host.size() <= 253 && host.back() != '.');
    while (!host.empty()) {
        const auto dot = host.find('.');
        const auto part = host.substr(0, dot);
        require(!part.empty() && part.size() <= 63 && part.front() != '-' && part.back() != '-' &&
                part.find_first_not_of("abcdefghijklmnopqrstuvwxyz0123456789-") == Bytes::npos);
        if (dot == Bytes::npos)
            break;
        host.remove_prefix(dot + 1);
    }
    return std::string(authority);
}

std::string displayCode() {
    // For visual comparison only. The two actual capabilities are 256 bits each.
    uint32_t n = 0;
    for (unsigned char byte : randomBytes(4))
        n = (n << 8) | byte;
    return std::to_string(1000000 + n % 1000000).substr(1);
}

bool active(const Json &family, const std::string &resource, int64_t now) {
    return !family.is_null() && family.at("resource") == resource && family.at("until") > now;
}
} // namespace

OAuth::OAuth(Store &store)
    : origin(store.config.mcpOrigin), resource(origin.empty() ? "" : origin + "/mcp"),
      authority(parseAuthority(origin)), store_(store), pluginRedirect_(pluginRedirect(store.config)) {}

bool OAuth::acceptsHost(Bytes value) const {
    // Only the HTTPS default port is implicit. Do not change the canonical
    // issuer, resource or registered redirect used for OAuth comparisons.
    const auto canonical = [](Bytes host) {
        return host.ends_with(":443") && host.find(':') == host.size() - 4
                   ? host.substr(0, host.size() - 4)
                   : host;
    };
    const auto expected = canonical(authority);
    value = canonical(value);
    if (expected.empty() || value.size() != expected.size())
        return false;
    for (size_t i = 0; i < value.size(); ++i) {
        char c = value[i];
        if (c >= 'A' && c <= 'Z')
            c += 'a' - 'A';
        if (c != expected[i])
            return false;
    }
    return true;
}

void OAuth::purge(int64_t now) {
    std::erase_if(pending_, [&](const auto &it) { return it.second.expires <= now; });
    std::erase_if(grants_, [&](const auto &it) { return it.second.expires <= now; });
}

Pairing OAuth::begin(const Params &params, int64_t now) {
    const auto &redirect = get(params, "redirect_uri");
    require(!origin.empty() && get(params, "client_id") == Client &&
            (redirect == Redirect || redirect == pluginRedirect_) && get(params, "response_type") == "code" &&
            get(params, "resource") == resource && get(params, "code_challenge_method") == "S256");
    if (params.contains("scope"))
        require(get(params, "scope") == Scope, "invalid_scope");
    const auto &challenge = get(params, "code_challenge");
    const auto &state = get(params, "state");
    require(challenge.size() == 43 && challenge.find_first_not_of(UrlChars) == std::string::npos &&
            state.size() <= 2048);
    purge(now);
    require(pending_.size() + grants_.size() < 128, "temporarily_unavailable");
    Pairing pair{hex(randomBytes(32)), hex(randomBytes(32)), displayCode()};
    pending_.emplace(sha256(pair.browser),
                     Pending{pair.ticket, pair.code, state, challenge, "", redirect, now + 180});
    return pair;
}

RedirectResult OAuth::poll(const std::string &browser, int64_t now) {
    purge(now);
    const auto it = pending_.find(sha256(browser));
    require(isHex(browser, 64) && it != pending_.end(), "expired_request");
    const auto &p = it->second;
    RedirectResult result;
    if (p.decision == Pending::Waiting) {
        result.ticket = p.ticket;
        result.display = p.display;
        return result;
    }
    result.ready = true;
    result.denied = p.decision != Pending::Allow;
    result.state = p.state;
    result.redirect = p.redirect;
    if (!result.denied) {
        result.code = hex(randomBytes(32));
        grants_.emplace(sha256(result.code), Grant{p.phone, p.challenge, p.redirect, now + 60});
    }
    pending_.erase(it);
    return result;
}

void OAuth::disconnect(const std::string &phone) {
    auto &db = store_.db;
    db.transaction([&] {
        const auto id = db.get(ByPhone, phone);
        if (!id.is_null()) {
            db.erase(Families, id.get<std::string>());
            db.erase(ByPhone, phone);
        }
    });
    std::erase_if(pending_, [&](const auto &it) { return it.second.phone == phone; });
    std::erase_if(grants_, [&](const auto &it) { return it.second.phone == phone; });
}

Json OAuth::phone(const Json &cmd, const std::string &phone, int64_t now) {
    require(isHex(phone, 64), "unauthorized");
    purge(now);
    auto &db = store_.db;
    const auto &op = cmd.at("cmd");
    if (op == "mcp_disconnect") {
        require(cmd.size() == 2);
        disconnect(phone);
        return {{"connected", false}};
    }
    if (op == "mcp_status") {
        require(cmd.size() == 2);
        if (origin.empty())
            return {{"enabled", false}, {"connected", false}};
        auto id = db.get(ByPhone, phone);
        auto family = id.is_null() ? Json(nullptr) : db.get(Families, id.get<std::string>());
        const bool connected = active(family, resource, now);
        Json info{{"enabled", true},
                  {"connected", connected},
                  {"url", resource},
                  {"device_count", store_.linkedDevices(phone).size()}};
        if (connected) {
            info["authorized_at"] = family.at("created");
            info["expires_at"] = family.at("until");
        }
        return info;
    }
    require(!origin.empty(), "mcp_disabled");
    require((op == "mcp_preview" && cmd.size() == 3) ||
            (op == "mcp_decide" && cmd.size() == 4 && cmd.at("allow").is_boolean()));
    const auto ticket = cmd.at("ticket").get<std::string>();
    require(isHex(ticket, 64));
    auto it = std::find_if(pending_.begin(), pending_.end(),
                           [&](const auto &item) { return match(item.second.ticket, ticket); });
    require(it != pending_.end() && it->second.decision == Pending::Waiting, "expired_request");
    auto &p = it->second;
    if (op == "mcp_preview") {
        const auto count = store_.linkedDevices(phone).size();
        require(count > 0, "no_recorders");
        require(p.phone.empty() || p.phone == phone, "expired_request");
        p.phone = phone;
        return {{"client", "ChatGPT"},   {"url", resource},   {"scope", Scope},
                {"device_count", count}, {"code", p.display}, {"expires_in", p.expires - now}};
    }
    require(p.phone == phone, "expired_request");
    const bool allow = cmd.at("allow");
    if (allow)
        require(!store_.linkedDevices(phone).empty(), "no_recorders");
    p.decision = allow ? Pending::Allow : Pending::Deny;
    p.ticket.clear();
    return {{"allowed", allow}};
}

// A random prefix identifies a grant, never a phone. Only hashes of the full
// access and refresh tokens are persisted. Both tokens are bound to the origin.
Json OAuth::issue(const std::string &id, Json grant, int64_t now) {
    const auto access = id + hex(randomBytes(32));
    const auto refresh = id + hex(randomBytes(32));
    const auto seconds = std::min<int64_t>(AccessSeconds, grant.at("until").get<int64_t>() - now);
    grant["access"] = sha256(access);
    grant["refresh"] = sha256(refresh);
    grant["access_until"] = now + seconds;
    const auto phone = grant.at("phone").get<std::string>();
    auto &db = store_.db;
    db.transaction([&] {
        auto old = db.get(ByPhone, phone);
        if (!old.is_null() && old != id)
            db.erase(Families, old.get<std::string>());
        db.put(Families, id, grant);
        db.put(ByPhone, phone, id);
    });
    return {{"access_token", access}, {"refresh_token", refresh}, {"token_type", "Bearer"},
            {"expires_in", seconds},  {"scope", Scope},           {"resource", resource}};
}

Json OAuth::exchange(const Params &params, int64_t now) {
    purge(now);
    require(!origin.empty() && get(params, "client_id") == Client, "invalid_client");
    if (params.contains("scope"))
        require(get(params, "scope") == Scope, "invalid_scope");
    if (get(params, "grant_type") == "authorization_code") {
        require(get(params, "resource") == resource, "invalid_grant");
        const auto &code = get(params, "code");
        const auto it = grants_.find(sha256(code));
        require(isHex(code, 64) && it != grants_.end() &&
                    get(params, "redirect_uri") == it->second.redirect &&
                    match(it->second.challenge, pkce(get(params, "code_verifier"))),
                "invalid_grant");
        auto phone = it->second.phone;
        grants_.erase(it);
        require(!store_.linkedDevices(phone).empty(), "invalid_grant");
        return issue(hex(randomBytes(16)),
                     {{"phone", phone},
                      {"created", now},
                      {"resource", resource},
                      {"until", now + Lifetime},
                      {"spent", Json::array()}},
                     now);
    }
    require(get(params, "grant_type") == "refresh_token", "unsupported_grant_type");
    require(!params.contains("resource") || get(params, "resource") == resource, "invalid_grant");
    const auto &token = get(params, "refresh_token");
    require(isHex(token, 96), "invalid_grant");
    const auto id = token.substr(0, 32);
    auto grant = store_.db.get(Families, id);
    require(active(grant, resource, now), "invalid_grant");
    const auto digest = sha256(token);
    auto &spent = grant.at("spent");
    if (!match(grant.at("refresh").get<std::string>(), digest)) {
        // A random string with a known family prefix must never log someone out.
        if (std::find(spent.begin(), spent.end(), digest) != spent.end())
            disconnect(grant.at("phone"));
        throw RequestError("invalid_grant");
    }
    require(spent.size() < 2048, "invalid_grant");
    spent.push_back(digest);
    return issue(id, std::move(grant), now);
}

std::string OAuth::bearer(const std::string &token, int64_t now) const {
    require(isHex(token, 96) && !origin.empty(), "invalid_token");
    const auto grant = store_.db.get(Families, token.substr(0, 32));
    require(active(grant, resource, now) && grant.at("access_until") > now &&
                match(grant.at("access").get<std::string>(), sha256(token)),
            "invalid_token");
    return grant.at("phone");
}

void OAuth::revoke(const std::string &token) {
    if (!isHex(token, 96))
        return;
    const auto grant = store_.db.get(Families, token.substr(0, 32));
    if (grant.is_null() || grant.at("resource") != resource)
        return;
    const auto digest = sha256(token);
    if (match(grant.at("access").get<std::string>(), digest) ||
        match(grant.at("refresh").get<std::string>(), digest))
        disconnect(grant.at("phone"));
}
} // namespace clip::mcp
