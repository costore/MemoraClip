// SPDX-License-Identifier: Apache-2.0
#include "mcp/recordings.h"
#include "control/store.h"
#include "storage/marks.h"

#include <algorithm>
#include <charconv>

namespace clip::mcp {
namespace {
constexpr Bytes ResourcePrefix = "clip://recordings/";
std::string recorderId(const std::string &phone, const std::string &device) {
    return sha256("clip/mcp/recorder/" + phone + "/" + device).substr(0, 24);
}
std::string tag(const std::string &phone, const std::string &device, const std::string &scope) {
    return sha256("clip/mcp/recording/" + phone + "/" + device + "/" + scope).substr(0, 24);
}
bool validId(Bytes value) {
    return value.size() == 39 && sessionId(value.substr(0, 14)) && value[14] == '-' &&
           isHex(value.substr(15), 24);
}
std::string prefix(const std::string &device, const std::string &scope) {
    return basePath({{"device", device}, {"scope_id", scope}});
}
void only(const Json &args, std::initializer_list<Bytes> keys) {
    require(args.is_object());
    for (const auto &[key, value] : args.items())
        require(!value.is_null() && std::find(keys.begin(), keys.end(), key) != keys.end());
}
uint64_t number(const Json &args, const char *key, uint64_t fallback, uint64_t max) {
    if (!args.contains(key))
        return fallback;
    const auto &v = args.at(key);
    require(v.is_number_unsigned() && v.get<uint64_t>() <= max);
    return v.get<uint64_t>();
}
Json recordings(Store &store, const std::string &phone, const Json &args) {
    only(args, {"limit", "cursor", "recorder_id"});
    const auto limit = number(args, "limit", 20, 50);
    const auto before = args.value("cursor", "");
    const auto recorder = args.value("recorder_id", "");
    require(limit > 0 && (before.empty() || validId(before)) &&
            (recorder.empty() || isHex(recorder, 24)));
    // Merge bounded pages. The tie breaker includes the recorder scope, so
    // two recorders can have the same local session time without losing a row.
    struct Entry {
        std::string path;
        Json item;
    };
    std::map<std::string, Entry, std::greater<>> page;
    for (const auto &device : store.linkedDevices(phone)) {
        const auto alias = recorderId(phone, device);
        if (!recorder.empty() && recorder != alias)
            continue;
        bool liveAllowed;
        const auto scope = store.recordingScope(phone, device, &liveAllowed);
        if (scope.empty())
            continue;
        const auto base = prefix(device, scope);
        const auto suffix = tag(phone, device, scope);
        std::string end = ":";
        if (!before.empty())
            end = before.substr(0, 14) + (suffix < before.substr(15) ? ":" : "");
        for (const auto &rec : store.recordingPage(base, end, int(limit + 1), liveAllowed, true)) {
            const auto sid = rec.at("session").get<std::string>();
            const auto id = sid + "-" + suffix;
            Json item{{"id", id},
                      {"recorder_id", alias},
                      {"recorder_suffix", device.substr(12)},
                      {"session", sid},
                      {"opus_bytes", rec.at("audio_bytes")}};
            if (rec.value("live", false)) {
                for (const auto *key :
                     {"live", "streaming", "duration_ms", "missing_frames", "updated_at_ms"})
                    item[key] = rec.at(key);
                item["state"] = rec.value("waiting", false)       ? "waiting"
                                : rec.value("uploading", false)   ? "uploading"
                                : rec.at("streaming").get<bool>() ? "recording"
                                                                  : "syncing";
            } else {
                item["uploaded_at"] = rec.at("committed_at");
                if (rec.contains("duration_ms"))
                    item["duration_ms"] = rec.at("duration_ms");
            }
            page.emplace(id, Entry{base + sid, std::move(item)});
            if (page.size() > limit + 1)
                page.erase(std::prev(page.end()));
        }
    }
    // Read only the merged page, including historical rows without a marks flag.
    // Bound both copies of the MCP result without splitting a session's marks.
    auto result = Json::array();
    size_t remaining = MaxMarks;
    for (auto &[id, entry] : page) {
        if (result.size() == limit)
            break;
        auto marks = readMarks(store.config.root, entry.path);
        if (marks.size() > remaining)
            break;
        remaining -= marks.size();
        entry.item["mark_count"] = marks.size();
        entry.item["marks"] = marks;
        result.push_back(std::move(entry.item));
    }
    Json out{{"next_cursor", result.size() < page.size() ? result.back().at("id") : Json(nullptr)}};
    out["recordings"] = std::move(result);
    return out;
}
} // namespace

Audio audio(Store &store, const std::string &phone, const std::string &id, const Json &snapshot) {
    require(validId(id), "not_found");
    for (const auto &device : store.linkedDevices(phone)) {
        bool liveAllowed;
        auto scope = store.recordingScope(phone, device, &liveAllowed);
        if (scope.empty() || tag(phone, device, scope) != id.substr(15))
            continue;
        const auto session = prefix(device, scope) + id.substr(0, 14);
        require(!store.db.get(Sessions, session).is_null() ||
                    !store.db.get(Uploads, session).is_null() ||
                    (liveAllowed && !store.db.get(LiveSessions, session).is_null()), "not_found");
        Json request{{"cmd", "audio_info"}};
        if (snapshot.contains("snapshot_id") || snapshot.contains("snapshot_bytes")) {
            require(snapshot.contains("snapshot_id") && snapshot.contains("snapshot_bytes"));
            request["snapshot_id"] = snapshot.at("snapshot_id");
            request["snapshot_bytes"] = snapshot.at("snapshot_bytes");
        }
        auto info = store.playback.serve(store.db, session, request, liveAllowed);
        return {device, scope, id, std::move(info)};
    }
    throw RequestError("not_found");
}

std::string read(Store &store, const std::string &phone, const Audio &item, uint64_t offset,
                 uint64_t size) {
    // Recheck the link and scope even during a long download.
    bool liveAllowed;
    require(store.recordingScope(phone, item.device, &liveAllowed) == item.scope &&
                tag(phone, item.device, item.scope) == item.id.substr(15),
            "not_found");
    Json request{{"cmd", "audio_read"}, {"offset", offset}, {"length", size}};
    if (item.info.value("live", false)) {
        request["snapshot_bytes"] = item.info.at("snapshot_bytes");
        request["snapshot_id"] = item.info.at("snapshot_id");
    }
    auto result = store.playback.serve(store.db, prefix(item.device, item.scope) + item.id.substr(0, 14),
                                       request, liveAllowed);
    require(result.at("state") == "ready", "audio_unavailable");
    return result.at("base64");
}

Json tool(Store &store, const std::string &phone, Bytes name, const Json &args) {
    if (name == "list_recordings")
        return recordings(store, phone, args);
    if (name == "list_recorders") {
        only(args, {});
        auto items = Json::array();
        for (const auto &device : store.linkedDevices(phone))
            items.push_back({{"id", recorderId(phone, device)},
                             {"recorder_suffix", device.substr(12)},
                             {"available", !store.recordingScope(phone, device).empty()}});
        return {{"recorders", items}};
    }
    require(name == "download_audio");
    only(args, {"recording_id", "offset", "length", "snapshot_bytes", "snapshot_id"});
    const auto id = args.at("recording_id").get<std::string>();
    auto item = audio(store, phone, id, args);
    Json out = item.info;
    out["recording_id"] = id;
    if (out.at("state") != "ready")
        return out;
    const auto total = out.at("bytes").get<uint64_t>();
    out["url"] = store.oauth.resource + "/audio/" + id;
    out["requires_bearer"] = true;
    out["resource_uri"] = std::string(ResourcePrefix) + id;
    out["resource_full_read_supported"] = total <= Chunk;
    out["resource_chunk_uri_template"] = std::string(ResourcePrefix) + id + "/part/{index}";
    out["resource_chunk_count"] = (total + Chunk - 1) / Chunk;
    if (args.contains("offset") || args.contains("length")) {
        const bool live = out.value("live", false);
        auto offset = number(args, "offset", 0, live ? total : total - 1);
        const auto requested = number(args, "length", 16384, Chunk);
        require(requested != 0);
        const auto n = std::min(requested, total - offset);
        out["base64"] = n ? read(store, phone, item, offset, n) : std::string{};
        if (live)
            out["resume_offset"] = offset + n;
        out["offset"] = offset;
        out["next_offset"] = offset + n == total ? Json(nullptr) : Json(offset + n);
    }
    return out;
}

Json readResource(Store &store, const std::string &phone, const std::string &uri) {
    require(uri.starts_with(ResourcePrefix));
    const auto tail = uri.substr(ResourcePrefix.size());
    const auto sep = tail.find('/');
    const auto item = audio(store, phone, tail.substr(0, sep));
    require(item.info.at("state") == "ready", "audio_unavailable");
    const auto total = item.info.at("bytes").get<uint64_t>();
    uint64_t offset = 0;
    if (sep == std::string::npos) {
        require(total <= Chunk, "use_chunks");
    } else {
        require(tail.substr(sep, 6) == "/part/");
        const auto index = tail.substr(sep + 6);
        uint64_t i = 0;
        auto [end, ec] = std::from_chars(index.data(), index.data() + index.size(), i);
        require(ec == std::errc{} && end == index.data() + index.size() && i <= (total - 1) / Chunk);
        offset = i * Chunk;
    }
    Json entry{{"uri", uri},
               {"mimeType", sep == std::string::npos ? "audio/wav" : "application/octet-stream"},
               {"blob", read(store, phone, item, offset, std::min(Chunk, total - offset))}};
    return {{"contents", Json::array({entry})}};
}
Json tools() {
    auto tools = Json::array();
    const Json security = Json::array({{{"type", "oauth2"}, {"scopes", Json::array({Scope})}}});
    auto add = [&](Bytes name, Bytes title, Bytes description, const Json &properties, Json required) {
        tools.push_back({{"name", name},
                         {"title", title},
                         {"description", description},
                         {"inputSchema",
                          {{"type", "object"},
                           {"properties", properties},
                           {"required", required},
                           {"additionalProperties", false}}},
                         {"annotations",
                          {{"readOnlyHint", true},
                           {"destructiveHint", false},
                           {"idempotentHint", true},
                           {"openWorldHint", false}}},
                         {"securitySchemes", security},
                         {"_meta", {{"securitySchemes", security}}}});
    };
    add("list_recorders", "List Clip recorders",
        "List the recorders currently linked to the phone that approved this connection. "
        "The suffix is the last four characters of the recorder ID.",
        Json::object(), Json::array());
    const Json text{{"type", "string"}};
    add("list_recordings", "List Clip recordings",
        "List cloud recordings including uploads in progress, newest local session first. "
        "live=true indicates a preview (recording, syncing, uploading or waiting). "
        "Duration zero means audio is pending. Gaps are counted in missing_frames pending final sync. "
        "One session is one recording. Session is YYYYMMDDhhmmss on the recorder clock. "
        "Each recording includes marks (bookmark offsets in whole seconds from recording start) "
        "and mark_count (the array length). With no available bookmarks these are [] and 0. "
        "Pass next_cursor as cursor to continue, or recorder_id from list_recorders to filter.",
        {{"limit", {{"type", "integer"}, {"minimum", 1}, {"maximum", 50}}},
         {"cursor", text},
         {"recorder_id", text}},
        Json::array());
    add("download_audio", "Read Clip audio",
        "Get the duration and authenticated WAV URL for a list_recordings id. The URL needs the "
        "same OAuth bearer. Never share the token. For tool-only access pass offset=0 and use "
        "next_offset until null. Concatenate decoded base64 bytes in order. For resources/read use "
        "resource_uri for a small file or resource_chunk_uri_template with a zero-based index. "
        "For live=true, pass snapshot_id and snapshot_bytes together to finish the same WAV. "
        "To read new PCM only, omit both and poll from resume_offset. Empty data is the live edge. "
        "On finalization or snapshot change read the final WAV from zero, as gaps may be filled. "
        "If state is preparing, retry shortly.",
        {{"recording_id", text},
         {"snapshot_id", text},
         {"snapshot_bytes", {{"type", "integer"}, {"minimum", 1}}},
         {"offset", {{"type", "integer"}, {"minimum", 0}}},
         {"length", {{"type", "integer"}, {"minimum", 1}, {"maximum", Chunk}}}},
        Json::array({"recording_id"}));
    return tools;
}
} // namespace clip::mcp
