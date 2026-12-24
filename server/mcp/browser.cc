// SPDX-License-Identifier: Apache-2.0
#include "mcp/http.h"
#include "control/store.h"
#include <qrcodegen.hpp>

namespace clip::mcp {
namespace {
constexpr Bytes Cookie = "__Host-ClipMCP";
std::string cookieValue(Bytes cookies) {
    while (!cookies.empty()) {
        auto end = cookies.find(';');
        auto part = cookies.substr(0, end);
        while (!part.empty() && part.front() == ' ')
            part.remove_prefix(1);
        if (part.starts_with(Cookie) && part.size() > Cookie.size() && part[Cookie.size()] == '=')
            return std::string(part.substr(Cookie.size() + 1));
        if (end == Bytes::npos)
            break;
        cookies.remove_prefix(end + 1);
    }
    return {};
}

std::string cookie(const std::string &value) {
    return std::string(Cookie) + "=" + value +
           "; Path=/; Secure; HttpOnly; SameSite=Lax; Max-Age=" + (value.empty() ? "0" : "180");
}

std::string qrSvg(const std::string &ticket) {
    using qrcodegen::QrCode;
    const auto text = "clip-mcp:v1:" + ticket;
    const auto qr = QrCode::encodeText(text.c_str(), QrCode::Ecc::MEDIUM);
    const auto n = qr.getSize();
    std::string path;
    for (int y = 0; y < n; ++y)
        for (int x = 0; x < n; ++x)
            if (qr.getModule(x, y))
                path += "M" + std::to_string(x + 4) + " " + std::to_string(y + 4) + "h1v1h-1z";
    const auto side = std::to_string(n + 8);
    return R"(<svg role="img" aria-label="Clip 扫码授权" viewBox="0 0 )" + side + " " + side +
           R"(" shape-rendering="crispEdges"><path d=")" + path + R"("/></svg>)";
}

Response page(const std::string &ticket, const std::string &code) {
    // Only the pairing ticket is visible to the scanner. The browser binding,
    // OAuth state, verifier and bearer tokens never appear in this document.
    const bool pending = !ticket.empty();
    auto nonce = hex(randomBytes(16));
    std::string html = R"HTML(<!doctype html><html lang="zh-CN"><head><meta charset="utf-8">
<meta name="viewport" content="width=device-width,initial-scale=1">
<title>连接 ChatGPT · Memora Clip</title>)HTML";
    if (pending)
        html += R"(<meta http-equiv="refresh" content="3;url=/oauth/continue">)";
    html += "<style nonce=\"" + nonce + R"HTML(">
*{box-sizing:border-box}body{margin:0;background:#f5f5f7;color:#1c1c1e;
font:16px/1.65 -apple-system,BlinkMacSystemFont,"PingFang SC",sans-serif}
main{width:min(432px,93vw);margin:5vh auto;background:white;border-radius:26px;
padding:28px;text-align:center;box-shadow:0 12px 48px #19191b0a}
b{font-size:17px;letter-spacing:-.4px}h1{font-size:25px;margin:15px 0 8px}
p{margin:8px 0;color:#56565f}svg{display:block;width:min(248px,100%);margin:10px auto}
strong{font-size:26px;letter-spacing:5px;font-variant-numeric:tabular-nums}
small{display:block;font-size:13px;color:#67676d;margin-top:18px}
hr{border:none;border-top:1px solid #ececef;margin:18px 0}
</style></head><body><main><b>Memora Clip</b>)HTML";
    if (pending) {
        html += R"HTML(<h1>连接 ChatGPT</h1>
<p>在 Clip App 中进入「设置 → ChatGPT」<br>点击「扫码授权」，核对下方数字。</p>)HTML";
        html += qrSvg(ticket) + "<strong>" + code + "</strong>";
        html += R"HTML(<hr><p>允许 ChatGPT 只读访问这部手机当前和以后关联的录音机的云端录音，包括正在边录边传的内容。</p>
<small>二维码 3 分钟内有效。请勿转发或扫描他人发来的二维码。确认后此页将自动返回 ChatGPT。</small>)HTML";
    } else {
        html += R"(<h1>授权已过期</h1><p>请回到 ChatGPT 重新连接 Clip。</p>)";
    }
    html += "</main></body></html>";
    Response res(pending ? 200 : 400, std::move(html), "text/html; charset=utf-8");
    res.headers["Content-Security-Policy"] = "default-src 'none'; frame-ancestors 'none'; base-uri "
                                             "'none'; form-action 'none'; style-src 'nonce-" +
                                             nonce + "'";
    return res;
}

Response json(int code, const Json &body) {
    return Response(code, body.dump());
}

Response metadata(const OAuth &auth) {
    return json(200, {{"issuer", auth.origin},
                      {"authorization_endpoint", auth.origin + "/oauth/authorize"},
                      {"token_endpoint", auth.origin + "/oauth/token"},
                      {"registration_endpoint", auth.origin + "/oauth/register"},
                      {"revocation_endpoint", auth.origin + "/oauth/revoke"},
                      {"authorization_response_iss_parameter_supported", true},
                      {"response_types_supported", {"code"}},
                      {"grant_types_supported", {"authorization_code", "refresh_token"}},
                      {"code_challenge_methods_supported", {"S256"}},
                      {"token_endpoint_auth_methods_supported", {"none"}},
                      {"scopes_supported", {Scope}}});
}

// Only the public ChatGPT client is supported. Idempotent registration maps
// the exact allowlisted redirect URI to its preconfigured public client ID.
// No arbitrary callbacks, remote metadata lookups or client secrets.
Response registration(const Json &request) {
    if (!request.is_object() || request.at("redirect_uris") != Json::array({Redirect}))
        return json(400, {{"error", "invalid_redirect_uri"}});
    if (request.value("token_endpoint_auth_method", "none") != "none" ||
        (request.contains("response_types") && request.at("response_types") != Json::array({"code"})) ||
        (request.contains("scope") && request.at("scope") != Scope))
        return json(400, {{"error", "invalid_client_metadata"}});
    if (request.contains("grant_types")) {
        require(request.at("grant_types").is_array());
        for (const auto &grant : request.at("grant_types"))
            require(grant == "authorization_code" || grant == "refresh_token");
    }
    return json(201, {{"client_id", Client},
                      {"client_name", "ChatGPT"},
                      {"redirect_uris", Json::array({Redirect})},
                      {"response_types", {"code"}},
                      {"scope", Scope},
                      {"token_endpoint_auth_method", "none"},
                      {"grant_types", {"authorization_code", "refresh_token"}}});
}
} // namespace
Response oauthRequest(Store &store, const Request &req) {
    auto &auth = store.oauth;
    const auto &path = req.target;
    const auto now = unixTime();
    if (req.method == "GET") {
        if (path == "/.well-known/oauth-protected-resource" ||
            path == "/.well-known/oauth-protected-resource/mcp")
            return json(200, {{"resource", auth.resource},
                              {"authorization_servers", {auth.origin}},
                              {"scopes_supported", {Scope}},
                              {"bearer_methods_supported", {"header"}},
                              {"resource_name", "Memora Clip"}});
        if (path == "/.well-known/oauth-authorization-server")
            return metadata(auth);
        constexpr Bytes Authorize = "/oauth/authorize?";
        if (path.starts_with(Authorize)) {
            const auto p = auth.begin(decodeForm(Bytes(path).substr(Authorize.size())), now);
            auto result = page(p.ticket, p.code);
            result.headers["Set-Cookie"] = cookie(p.browser);
            return result;
        }
        if (path == "/oauth/continue") {
            RedirectResult p;
            try {
                p = auth.poll(cookieValue(req.header("cookie")), now);
            } catch (const RequestError &) {
                return page("", "");
            }
            if (!p.ready)
                return page(p.ticket, p.display);
            Response res(303);
            res.headers["Set-Cookie"] = cookie("");
            res.headers["Location"] = p.redirect + "?" +
                                      (p.denied ? "error=access_denied" : "code=" + p.code) +
                                      "&state=" + encode(p.state) + "&iss=" + encode(auth.origin);
            return res;
        }
    }
    if (req.method == "POST") {
        const auto &header = req.header("content-type");
        const auto content = header.substr(0, header.find(';'));
        if (path == "/oauth/register" && content == "application/json")
            return registration(parseJson(req.body));
        if (content != "application/x-www-form-urlencoded")
            return Response(415);
        const auto params = decodeForm(req.body);
        if (path == "/oauth/token") {
            try {
                return json(200, auth.exchange(params, now));
            } catch (const RequestError &e) {
                return json(400, {{"error", e.what()}});
            }
        }
        if (path == "/oauth/revoke") {
            require(params.contains("token"));
            auth.revoke(params.at("token"));
            return Response(200);
        }
    }
    return Response(404);
}
} // namespace clip::mcp
