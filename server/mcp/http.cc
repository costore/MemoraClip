// SPDX-License-Identifier: Apache-2.0
#include "mcp/http.h"
#include "control/store.h"

#include <algorithm>
#include <cctype>
#include <charconv>
#include <cstdio>
#include <filesystem>
#include <sys/stat.h>
#include <unistd.h>

namespace clip::mcp {
namespace {
constexpr auto MaxBody = 32 * 1024;
const char *reason(int status) {
    switch (status) {
    case 200:
        return "OK";
    case 201:
        return "Created";
    case 202:
        return "Accepted";
    case 206:
        return "Partial Content";
    case 303:
        return "See Other";
    case 400:
        return "Bad Request";
    case 401:
        return "Unauthorized";
    case 403:
        return "Forbidden";
    case 404:
        return "Not Found";
    case 405:
        return "Method Not Allowed";
    case 413:
        return "Content Too Large";
    case 415:
        return "Unsupported Media Type";
    case 416:
        return "Range Not Satisfiable";
    case 429:
        return "Too Many Requests";
    case 503:
        return "Service Unavailable";
    default:
        return "Internal Server Error";
    }
}
std::string decode(Bytes raw) {
    std::string out;
    for (size_t i = 0; i < raw.size(); ++i) {
        unsigned char c = raw[i];
        if (c == '%') {
            require(i + 2 < raw.size());
            unsigned value = 0;
            const auto *at = raw.data() + i + 1;
            auto [end, error] = std::from_chars(at, at + 2, value, 16);
            require(error == std::errc{} && end == at + 2);
            c = value;
            i += 2;
        } else if (c == '+') {
            c = ' ';
        }
        require(c >= 32 && c < 127);
        out += char(c);
    }
    return out;
}
Request &self(http_parser *p) {
    return *static_cast<Request *>(p->data);
}
} // namespace

std::string encode(Bytes value) {
    constexpr auto digits = "0123456789ABCDEF";
    std::string result;
    for (unsigned char c : value) {
        if (std::isalnum(c) || c == '-' || c == '_' || c == '.' || c == '~') {
            result += char(c);
        } else {
            result += '%';
            result += digits[c >> 4];
            result += digits[c & 15];
        }
    }
    return result;
}

Params decodeForm(Bytes raw) {
    Params params;
    while (!raw.empty()) {
        auto split = raw.find('&');
        auto part = raw.substr(0, split);
        auto eq = part.find('=');
        require(eq != Bytes::npos && eq > 0 && params.size() < 32);
        require(params.emplace(decode(part.substr(0, eq)), decode(part.substr(eq + 1))).second);
        if (split == Bytes::npos)
            break;
        raw.remove_prefix(split + 1);
    }
    return params;
}

std::string Response::wire() const {
    auto size = stream ? stream->end - stream->offset : body.size();
    auto text = "HTTP/1.1 " + std::to_string(status) + " " + reason(status) +
                "\r\nConnection: close\r\nCache-Control: no-store\r\nPragma: no-cache"
                "\r\nReferrer-Policy: no-referrer\r\nX-Frame-Options: DENY"
                "\r\nX-Content-Type-Options: nosniff\r\nContent-Type: " +
                type + "\r\nContent-Length: " + std::to_string(size) + "\r\n";
    for (const auto &[name, value] : headers) {
        require(value.find_first_of("\r\n") == std::string::npos);
        text += name + ": " + value + "\r\n";
    }
    return text + "\r\n" + body;
}

Request::Request() {
    http_parser_init(&parser_, HTTP_REQUEST);
    parser_.data = this;
}
int Request::commitHeader() {
    if (key_.empty())
        return 0;
    std::transform(key_.begin(), key_.end(), key_.begin(),
                   [](unsigned char c) { return std::tolower(c); });
    while (!value_.empty() && (value_.back() == ' ' || value_.back() == '\t'))
        value_.pop_back();
    if (headers_.size() >= 80 || !headers_.emplace(key_, value_).second)
        return 1;
    key_.clear();
    value_.clear();
    inValue_ = false;
    return 0;
}

bool Request::feed(Bytes input) {
    received_ += input.size();
    require(!complete_ && received_ <= 48 * 1024);
    http_parser_settings cb{};
    cb.on_message_begin = [](http_parser *p) { return int(self(p).complete_); };
    cb.on_url = [](http_parser *p, const char *s, size_t n) {
        return int(self(p).target.append(s, n).size() > 8192);
    };
    cb.on_header_field = [](http_parser *p, const char *s, size_t n) {
        auto &r = self(p);
        if (r.inValue_ && r.commitHeader())
            return 1;
        return int(r.key_.append(s, n).size() > 128);
    };
    cb.on_header_value = [](http_parser *p, const char *s, size_t n) {
        auto &r = self(p);
        r.inValue_ = true;
        return int(r.value_.append(s, n).size() > 8192);
    };
    cb.on_headers_complete = [](http_parser *p) {
        auto &r = self(p);
        if (r.commitHeader() || p->http_major != 1 || p->http_minor != 1 || p->upgrade ||
            r.headers_.contains("upgrade") || r.headers_.contains("expect") ||
            r.headers_.contains("content-encoding") ||
            ((p->flags & F_CONTENTLENGTH) && p->content_length > MaxBody))
            return -1;
        if (r.headers_.contains("transfer-encoding") &&
            (r.header("transfer-encoding") != "chunked" || r.headers_.contains("content-length")))
            return -1;
        r.method = p->method == HTTP_GET ? "GET" : p->method == HTTP_POST ? "POST" : "OTHER";
        return 0;
    };
    cb.on_body = [](http_parser *p, const char *s, size_t n) {
        return int(self(p).body.append(s, n).size() > MaxBody);
    };
    cb.on_message_complete = [](http_parser *p) {
        auto &r = self(p);
        if (r.complete_ || !r.key_.empty())
            return 1;
        r.complete_ = true;
        return 0;
    };
    auto consumed = http_parser_execute(&parser_, &cb, input.data(), input.size());
    require(consumed == input.size() && HTTP_PARSER_ERRNO(&parser_) == HPE_OK && !parser_.upgrade);
    return complete_;
}

const std::string &Request::header(Bytes name) const {
    static const std::string empty;
    auto it = headers_.find(name);
    return it == headers_.end() ? empty : it->second;
}

// Operator-only, short-lived connection diagnostics. Only fixed labels and
// the response status reach stderr. Never log user input or response bodies.
void Request::diagnose(const Store &store, const Response &response) const noexcept {
    try {
        if (store.config.mcpKey.empty() || target.starts_with("/mcp/audio/"))
            return;
        const auto dir = std::filesystem::path(store.config.mcpKey).parent_path();
        struct stat st{};
        const auto now = unixTime();
        if (lstat((dir / "mcp-diagnostics").c_str(), &st) || !S_ISREG(st.st_mode) ||
            st.st_uid != geteuid() || (st.st_mode & 0077) || st.st_size || st.st_mtime > now ||
            now - st.st_mtime >= 900)
            return;
        // All requests run on one libhv event loop.
        static int64_t window = 0;
        static int events = 0;
        if (now / 60 != window) {
            window = now / 60;
            events = 0;
        }
        if (events >= 90)
            return;
        const char *step = "request";
        if (!complete_)
            step = "parse";
        else if (!store.oauth.acceptsHost(header("host")))
            step = "host";
        else if (response.status == 403)
            step = "origin";
        else if (target.starts_with("/.well-known/"))
            step = "discovery";
        else if (target.starts_with("/oauth/authorize?"))
            step = "authorize";
        else if (target == "/oauth/continue") {
            if (response.status == 200)
                return;
            step = response.status != 303 ? "expired"
                   : response.headers.at("Location").find("?error=") != std::string::npos
                       ? "denied" : "approved";
        } else if (target == "/oauth/register")
            step = "register";
        else if (target == "/oauth/token") {
            step = "token";
            if (response.status == 400) {
                const auto params = decodeForm(body);
                auto exact = [&](Bytes key, Bytes value) {
                    auto it = params.find(key);
                    return it != params.end() && it->second == value;
                };
                if (!exact("client_id", Client))
                    step = "token-client";
                else if (params.contains("scope") && !exact("scope", Scope))
                    step = "token-scope";
                else if (!exact("grant_type", "authorization_code"))
                    step = "token-other";
                else if (!exact("resource", store.oauth.resource))
                    step = "token-resource";
                else if (!params.contains("redirect_uri") || !params.contains("code") ||
                         !params.contains("code_verifier"))
                    step = "token-fields";
                else
                    step = "token-grant";
            }
        } else if (target == "/mcp")
            step = "rpc";
        ++events;
        std::fprintf(stderr, "mcp %s %d\n", step, response.status);
    } catch (...) {
        // Troubleshooting must never affect requests.
    }
}

Response Request::dispatch(Store &store) const {
    const auto &auth = store.oauth;
    if (!complete_ || auth.origin.empty() || !auth.acceptsHost(header("host")))
        return Response(400);
    if (headers_.contains("origin") && header("origin") != auth.origin &&
        header("origin") != "https://chatgpt.com")
        return Response(403);
    if (method == "OTHER" || (method == "GET" && !body.empty()))
        return Response(405);
    try {
        if (target == "/mcp" || target.starts_with("/mcp/audio/"))
            return mcpRequest(store, *this);
        return oauthRequest(store, *this);
    } catch (const RequestError &) {
        return Response(400, R"({"error":"invalid_request"})");
    } catch (const Json::exception &) {
        return Response(400, R"({"error":"invalid_request"})");
    } catch (const std::exception &) {
        return Response(500, R"({"error":"server_error"})");
    }
}
} // namespace clip::mcp
