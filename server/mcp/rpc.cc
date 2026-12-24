// SPDX-License-Identifier: Apache-2.0
#include "mcp/http.h"
#include "control/store.h"

#include <algorithm>
#include <array>
#include <charconv>

namespace clip::mcp {
namespace {
constexpr Bytes Modern = "2026-07-28", Preferred = "2025-11-25";
constexpr std::array<Bytes, 4> Versions{Modern, Preferred, "2025-06-18", "2025-03-26"};
bool supports(Bytes version) {
    return std::find(Versions.begin(), Versions.end(), version) != Versions.end();
}

Response challenge(const OAuth &auth, bool invalid) {
    std::string value = "Bearer resource_metadata=\"" + auth.origin +
                        "/.well-known/oauth-protected-resource/mcp\", scope=\"recordings.read\"";
    if (invalid)
        value += ", error=\"invalid_token\"";
    Response reply(401, R"({"error":"unauthorized"})");
    reply.headers["WWW-Authenticate"] = value;
    return reply;
}

uint64_t decimal(Bytes text) {
    uint64_t n = 0;
    auto [end, error] = std::from_chars(text.data(), text.data() + text.size(), n);
    require(error == std::errc{} && end == text.data() + text.size());
    return n;
}

Response audioResponse(Store &s, const Request &request, const std::string &token,
                       const std::string &phone) {
    if (request.method != "GET")
        return Response(405);
    Audio track;
    try {
        track = audio(s, phone, request.target.substr(Bytes("/mcp/audio/").size()));
    } catch (const RequestError &) {
        return Response(404);
    }
    if (track.info.at("state") != "ready") {
        Response result(503, R"({"error":"preparing"})");
        result.headers["Retry-After"] = "2";
        return result;
    }
    auto total = track.info.at("bytes").get<uint64_t>();
    auto begin = uint64_t{0}, end = total;
    const auto &range = request.header("range");
    const auto etag = "\"" + sha256(track.id + ":" + track.info.value("snapshot_id", "final") + ":" + std::to_string(total)) + "\"";
    const auto &ifRange = request.header("if-range");
    const bool partial = !range.empty() && (ifRange.empty() || ifRange == etag);
    if (partial) {
        try {
            require(range.starts_with("bytes="));
            const auto spec = Bytes(range).substr(6);
            const auto dash = spec.find('-');
            require(dash != Bytes::npos);
            if (dash == 0) {
                auto tail = decimal(spec.substr(1));
                require(tail != 0);
                begin = total - std::min(total, tail);
            } else {
                begin = decimal(spec.substr(0, dash));
                if (dash + 1 < spec.size())
                    end = std::min(decimal(spec.substr(dash + 1)), total - 1) + 1;
                require(begin < end);
            }
        } catch (const RequestError &) {
            Response result(416);
            result.headers["Content-Range"] = "bytes */" + std::to_string(total);
            return result;
        }
    }
    Response reply(partial ? 206 : 200, "", "audio/wav");
    reply.headers["Accept-Ranges"] = "bytes";
    reply.headers["ETag"] = etag;
    reply.headers["Content-Disposition"] =
        "attachment; filename=\"Clip-" + track.id.substr(0, 14) + ".wav\"";
    if (partial)
        reply.headers["Content-Range"] = "bytes " + std::to_string(begin) + "-" +
                                         std::to_string(end - 1) + "/" + std::to_string(total);
    reply.stream = Stream{token, std::move(track), begin, end};
    return reply;
}

Response error(const Json &id, int code, Bytes message, int status = 200, Json data = nullptr) {
    Json problem{{"code", code}, {"message", message}};
    if (!data.is_null())
        problem["data"] = std::move(data);
    return Response(status, Json{{"jsonrpc", "2.0"}, {"id", id}, {"error", problem}}.dump());
}
Response rpc(Store &s, const Request &r, const std::string &phone, const Json &cmd) {
    if (!cmd.is_object() || cmd.value("jsonrpc", "") != "2.0" || !cmd.contains("method") ||
        !cmd.at("method").is_string())
        return error(nullptr, -32600, "Invalid Request", 400);
    auto id = cmd.contains("id") ? cmd.at("id") : Json(nullptr);
    auto method = cmd.at("method").get<std::string>();
    Json params = cmd.value("params", Json::object());
    if (!params.is_object())
        return error(id, -32602, "Invalid parameters", 400);
    const auto &version = r.header("mcp-protocol-version");
    if (!version.empty() && !supports(version))
        return error(id, -32022, "Unsupported protocol version", 400, {{"supported", Versions}});
    const auto meta = params.value("_meta", Json::object());
    constexpr auto VersionKey = "io.modelcontextprotocol/protocolVersion";
    const auto declared = meta.value(VersionKey, "");
    if (version == Modern || !declared.empty()) {
        if (version != Modern || declared != version || r.header("mcp-method") != method ||
            (method == "tools/call" && r.header("mcp-name") != params.value("name", "")) ||
            (method == "resources/read" && r.header("mcp-name") != params.value("uri", "")))
            return error(id, -32020, "Header mismatch", 400);
    }
    if (!cmd.contains("id") && method.starts_with("notifications/"))
        return Response(202);
    if (!id.is_string() && !id.is_number_integer())
        return error(nullptr, -32600, "Invalid Request", 400);
    auto result = [&](const Json &id, Json payload) {
        if (version == Modern)
            payload["resultType"] = "complete";
        return Response(200,
                        Json{{"jsonrpc", "2.0"}, {"id", id}, {"result", std::move(payload)}}.dump());
    };
    if (method == "ping")
        return result(id, Json::object());
    if (method == "initialize" || method == "server/discover") {
        Json info{
            {"serverInfo", {{"name", "memora-clip"}, {"title", "Memora Clip"}, {"version", "1.0.0"}}},
            {"capabilities", {{"tools", Json::object()}, {"resources", Json::object()}}},
            {"instructions",
             "Read-only access to Clip cloud recordings, including live uploads. One session is one recording."}};
        if (method == "initialize") {
            auto wanted = params.value("protocolVersion", "");
            info["protocolVersion"] = supports(wanted) && wanted != Modern ? Bytes(wanted) : Preferred;
        } else {
            info["supportedVersions"] = Versions;
            info["_meta"] = {{"io.modelcontextprotocol/serverInfo", info.at("serverInfo")}};
            info.erase("serverInfo");
        }
        return result(id, info);
    }
    if (method == "tools/list")
        return result(id, {{"tools", tools()}});
    if (method == "resources/list")
        return result(id, {{"resources", Json::array()}});
    if (method == "resources/templates/list")
        return result(id,
                      {{"resourceTemplates",
                        Json::array({{{"uriTemplate", "clip://recordings/{recording_id}"},
                                      {"name", "Clip recording"},
                                      {"mimeType", "audio/wav"}},
                                     {{"uriTemplate", "clip://recordings/{recording_id}/part/{index}"},
                                      {"name", "Clip WAV chunk"},
                                      {"mimeType", "application/octet-stream"}}})}});
    if (method == "resources/read") {
        try {
            return result(id, readResource(s, phone, params.at("uri").get<std::string>()));
        } catch (const RequestError &) {
            return error(id, -32002, "Resource unavailable");
        } catch (const Json::exception &) {
            return error(id, -32602, "Invalid parameters");
        }
    }
    if (method != "tools/call")
        return error(id, -32601, "Method not found");
    const auto name = params.value("name", "");
    if (name != "list_recorders" && name != "list_recordings" && name != "download_audio")
        return error(id, -32602, "Unknown tool");
    try {
        auto output = tool(s, phone, name, params.value("arguments", Json::object()));
        Json text{{"type", "text"}, {"text", output.dump()}};
        return result(
            id, {{"content", Json::array({text})}, {"structuredContent", output}, {"isError", false}});
    } catch (const RequestError &e) {
        if (Bytes(e.what()) == "invalid_request")
            return error(id, -32602, "Invalid arguments");
        Json message{{"type", "text"}, {"text", "Recording unavailable. Refresh the recording list."}};
        return result(id, {{"isError", true}, {"content", Json::array({message})}});
    } catch (const Json::exception &) {
        return error(id, -32602, "Invalid arguments");
    }
}
} // namespace
Response mcpRequest(Store &store, const Request &req) {
    const auto &authorization = req.header("authorization");
    if (!authorization.starts_with("Bearer "))
        return challenge(store.oauth, !authorization.empty());
    const auto token = authorization.substr(7);
    std::string phone;
    try {
        phone = store.oauth.bearer(token, unixTime());
    } catch (const RequestError &) {
        return challenge(store.oauth, true);
    }
    if (req.target.starts_with("/mcp/audio/"))
        return audioResponse(store, req, token, phone);
    if (req.method != "POST") {
        Response reply(405);
        reply.headers["Allow"] = "POST";
        return reply;
    }
    const auto &content = req.header("content-type");
    if (content.substr(0, content.find(';')) != "application/json")
        return Response(415);
    Json cmd;
    try {
        cmd = parseJson(req.body);
    } catch (const std::exception &) {
        return error(nullptr, -32700, "Parse error", 400);
    }
    try {
        return rpc(store, req, phone, cmd);
    } catch (const Json::exception &) {
        return error(nullptr, -32600, "Invalid Request", 400);
    }
}
} // namespace clip::mcp
