// SPDX-License-Identifier: Apache-2.0
#include "common/test.h"
#include "mcp/oauth.h"

using namespace clip;
using namespace clip::mcp;

int main() {
    Fixture f;
    {
        f.config.mcpOrigin = "https://clip.example.org:8443";
        Store s(f.config);
        CHECK(s.oauth.acceptsHost("CLIP.EXAMPLE.ORG:8443"));
        CHECK(!s.oauth.acceptsHost("clip.example.org"));
        CHECK(!s.oauth.acceptsHost("clip.example.org:443"));
        CHECK(!s.oauth.acceptsHost("clip.example.org:8443:443"));
    }
    f.config.mcpOrigin = "https://clip.example.org";
    const auto resource = f.config.mcpOrigin + "/mcp";
    const std::string redirect = "https://chatgpt.com/connector_platform_oauth_redirect";
    // RFC 7636, Appendix B.
    const std::string verifier = "dBjftJeZ4CVP-mB92K27uhbUJU1p1r_wW1gFWFOEjXk";
    const std::string challenge = "E9Melhoa2OwvFrEMTJguCHaoeK1t8URWbuGJSstw-cM";
    const auto other = hex(randomBytes(32));
    std::string access, refresh;
    auto denied = [](auto fn) {
        try {
            fn();
        } catch (const RequestError &) {
            return true;
        }
        return false;
    };
    const Params auth{{"response_type", "code"},     {"state", "state+with/escapes"},
                      {"scope", "recordings.read"},  {"resource", resource},
                      {"client_id", "clip-chatgpt"}, {"redirect_uri", redirect},
                      {"code_challenge", challenge}, {"code_challenge_method", "S256"}};
    int64_t now = unixTime();
    {
        Store s(f.config);
        CHECK(s.oauth.acceptsHost("clip.example.org") && s.oauth.acceptsHost("CLIP.Example.org:443"));
        for (const char *host : {"clip.example.org.", "clip.example.org:8443", "clip.example.org:0443",
                                 "clip.example.org.example", "evil@clip.example.org", "", ":443"})
            CHECK(!s.oauth.acceptsHost(host));
        auto &o = s.oauth;
        auto preview = [&](const std::string &ticket, const std::string &phone) {
            return o.phone({{"cmd", "mcp_preview"}, {"v", 1}, {"ticket", ticket}}, phone, now);
        };
        auto decide = [&](const std::string &ticket, const std::string &phone, bool allow) {
            return o.phone({{"cmd", "mcp_decide"}, {"v", 1}, {"ticket", ticket}, {"allow", allow}},
                           phone, now);
        };
        for (auto field : {"client_id", "resource", "redirect_uri", "code_challenge_method",
                           "code_challenge", "response_type", "scope"}) {
            auto bad = auth;
            bad[field] = "unexpected";
            CHECK(denied([&] { o.begin(bad, now); }));
        }
        auto expired = o.begin(auth, now);
        now += 181;
        CHECK(denied([&] { preview(expired.ticket, f.owner); }));
        const auto qr = o.begin(auth, now);
        CHECK(qr.ticket != qr.browser);
        CHECK(denied([&] { preview(qr.ticket, f.owner); }));
        CHECK(f.call(s, "register").at("ok"));
        CHECK(denied([&] { decide(qr.ticket, f.owner, true); }));
        CHECK(preview(qr.ticket, f.owner).at("code") == qr.code);
        CHECK(denied([&] { decide(qr.ticket, other, true); }));
        CHECK(denied([&] { o.poll(qr.ticket, now); }));
        CHECK(!o.poll(qr.browser, now).ready);
        decide(qr.ticket, f.owner, true);
        CHECK(denied([&] { decide(qr.ticket, f.owner, true); }));
        auto reply = o.poll(qr.browser, now);
        CHECK(reply.ready && !reply.denied && reply.state == auth.at("state"));
        CHECK(denied([&] { o.poll(qr.browser, now); }));
        Params token{{"client_id", "clip-chatgpt"}, {"grant_type", "authorization_code"},
                     {"redirect_uri", redirect},    {"code", reply.code},
                     {"code_verifier", verifier},   {"resource", resource}};
        for (auto field : {"code_verifier", "redirect_uri", "resource", "client_id"}) {
            auto bad = token;
            bad[field] += "x";
            CHECK(denied([&] { o.exchange(bad, now); }));
        }
        auto issued = o.exchange(token, now);
        access = issued.at("access_token");
        refresh = issued.at("refresh_token");
        CHECK(o.bearer(access, now) == f.owner);
        CHECK(denied([&] { o.exchange(token, now); }));
        CHECK(denied([&] { o.bearer(refresh, now); }));
        CHECK(denied([&] { o.bearer(access, now + 3601); }));
        auto refused = o.begin(auth, now);
        preview(refused.ticket, f.owner);
        decide(refused.ticket, f.owner, false);
        CHECK(o.poll(refused.browser, now).denied);
    }
    {
        Store s(f.config);
        auto &o = s.oauth;
        CHECK(o.bearer(access, now) == f.owner);
        Params rotate{{"client_id", "clip-chatgpt"},
                      {"grant_type", "refresh_token"},
                      {"resource", resource},
                      {"refresh_token", refresh}};
        auto tokens = o.exchange(rotate, now);
        CHECK(denied([&] { o.bearer(access, now); }));
        CHECK(o.bearer(tokens.at("access_token"), now) == f.owner);
        CHECK(denied([&] { o.exchange(rotate, now); }));
        CHECK(denied([&] { o.bearer(tokens.at("access_token"), now); }));
    }
    return 0;
}
