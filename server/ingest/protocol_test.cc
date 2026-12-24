// SPDX-License-Identifier: Apache-2.0
#include "common/test.h"
#include "ingest/protocol.h"
#include "mcp/recordings.h"

#include <chrono>
#include <thread>

using namespace clip;

namespace {
const std::string sid = "20261222120000";
std::string raw(Bytes value) {
    std::string result;
    for (size_t i = 0; i < value.size(); i += 2)
        result += static_cast<char>(std::stoi(std::string(value.substr(i, 2)), nullptr, 16));
    return result;
}
Ack start(Receiver &rx, const Json &grant) {
    const auto bytes =
        raw(grant.at("device").get<std::string>() + grant.at("scope_id").get<std::string>());
    return rx.process({Hello, 1, "00000000000000", 0, 0, 0, bytes});
}
Ack send(Receiver &rx, uint8_t op, int i, Bytes contents, uint32_t offset = 0, uint32_t request = 2) {
    const auto total = static_cast<uint32_t>(contents.size());
    const auto body = raw(sha256(contents)) + "\1" + std::string(1, 0);
    return rx.process({op, request, sid, static_cast<uint16_t>(i), offset, total,
                       op == Begin  ? Bytes(body)
                       : op == Data ? contents.substr(offset, 256)
                                    : Bytes{}});
}
void complete(Receiver &rx, int i, Bytes contents) {
    CHECK(send(rx, Begin, i, contents).status == Partial);
    for (size_t n = 0; n < contents.size(); n += 256)
        CHECK(send(rx, Data, i, contents, n).status == Partial);
    CHECK(send(rx, Commit, i, contents).status == Stored);
}
void archive() {
    Fixture f;
    Json grant;
    const auto data = randomBytes(521);
    {
        Store store(f.config);
        grant = f.issue(store);
        Receiver rx(store, grant.at("handle"));
        CHECK(!rx.receive("not a message"));
        CHECK(start(rx, grant).status == Partial);
        CHECK(send(rx, Begin, 1, data).status == Partial);
        CHECK(send(rx, Data, 1, data, 256).status == Partial);
        CHECK(send(rx, Data, 1, std::string(521, 'a'), 256).status == Partial);
        CHECK(send(rx, Poll, 1, data).mask == 2);
        CHECK(send(rx, Commit, 1, data).status == Partial);
        CHECK(f.call(store, "list")["data"].empty());
    }
    Store store(f.config);
    Receiver rx(store, grant.at("handle"));
    CHECK(start(rx, grant).status == Partial);
    CHECK(send(rx, Begin, 1, data).mask == 2);
    CHECK(send(rx, Data, 1, data).status == Partial);
    CHECK(send(rx, Poll, 1, data).offset == 512);
    CHECK(send(rx, Data, 1, data, 512).status == Partial);
    CHECK(send(rx, Commit, 1, data).status == Stored);
    CHECK(send(rx, Commit, 1, data).status == Stored);
    CHECK(send(rx, Begin, 1, "changed").status == Conflict);
    const std::string finish("\0\1\1", 3);
    Message end{Finish, 4, sid, 0, 0, 0, finish};
    const std::string meta = Json{{"id", sid}, {"size", 521}, {"files", 1}, {"recording", false}}.dump();
    complete(rx, 0, meta);
    CHECK(rx.process(end).status == Invalid);
    complete(rx, Marks, Bytes("BMRK\1\0\7\0\0\0", 10));
    CHECK(rx.process(end).status == Stored);
    CHECK(rx.process(end).status == Stored);
    CHECK(send(rx, Begin, 2, data).status == Conflict);
    CHECK(f.call(store, "list")["data"].size() == 1);
    auto rows = f.call(store, "receipts", {{"session", sid}})["data"];
    CHECK(rows.size() == 3 && rows[1]["sha256"] == sha256(data));
    auto latest = f.issue(store, grant["scope_id"]);
    Receiver next(store, latest.at("handle"));
    CHECK(start(next, latest).status == Partial);
    CHECK(rx.process(end).status == Revoked);
    auto path = f.dir + "/recordings/" + f.device + "/" +
                grant["scope_id"].get<std::string>() + "/" + sid;
    std::ofstream(path + "/0001.opus", std::ios::binary) << randomBytes(521);
    CHECK(send(next, Begin, 1, data).status == StorageError);
    CHECK(next.process(end).status == StorageError);
    CHECK(f.call(store, "revoke")["ok"]);
    CHECK(next.process(end).status == Revoked);
}
void corruptOrDelayed() {
    Fixture f;
    Store store(f.config);
    auto g = f.issue(store);
    Receiver rx(store, g.at("handle"));
    CHECK(start(rx, g).status == Partial);
    CHECK(send(rx, Begin, 1, "abc", 0, 9).status == Partial);
    CHECK(send(rx, Begin, 0, "xyz", 0, 8).status == Invalid);
    CHECK(send(rx, Data, 1, "bad").status == Partial);
    CHECK(send(rx, Commit, 1, "abc").status == BadHash);
    CHECK(send(rx, Poll, 1, "abc").offset == 0);
    CHECK(send(rx, Data, 1, "abc").status == Partial);
    CHECK(send(rx, Commit, 1, "abc").status == Stored);
    CHECK(send(rx, Begin, 9999, "xyz", 0, 10).status == Partial);
    CHECK(rx.process({Finish, 11, sid, 0, 0, 0, Bytes("\0\1\0", 3)}).status == Conflict);
}
void liveHashMismatch() {
    for (const bool partial : {false, true}) {
        Fixture f;
        Store store(f.config);
        const auto grant = f.issue(store);
        const std::string frame = std::string("\x50\0\x98", 3) + std::string(79, 0);
        std::string burst;
        for (int i = 0; i < 13; ++i)
            burst += frame;
        {
            Receiver live(store, grant.at("handle"));
            CHECK(start(live, grant).status == Partial);
            CHECK(live.process({LiveOpen, 2, sid, 0, 0, 0, Bytes("\1\1\x3e\x80\24\62\15\0", 8)}).status == Partial);
            CHECK(live.process({LiveData, 3, sid, 13, 0, 1, burst}).status == Partial);
            CHECK(live.process({LiveClose, 4, sid, 0, 0, 0, {}}).status == Partial);
        }
        // A reused name or a damaged provisional recording is not a receipt.
        auto original = burst;
        original[50] ^= 1;
        if (partial)
            original += frame;
        Receiver rx(store, grant.at("handle"));
        CHECK(start(rx, grant).status == Partial);
        auto result = send(rx, Begin, 1, original);
        CHECK(result.status == Partial);
        if (partial) {
            CHECK(result.offset == 1024);
            CHECK(send(rx, Data, 1, original, 1024).status == Partial);
            CHECK(send(rx, Commit, 1, original).status == BadHash);
            result = send(rx, Begin, 1, original);
        }
        CHECK(result.offset == 0 && result.mask == 0 && f.call(store, "list")["data"].empty());
        complete(rx, 1, original);
        auto file = store.db.get(Files, basePath(grant) + sid + "/0001.opus");
        CHECK(file.at("sha256") == sha256(original));
        CHECK(file.at("live_bytes") == 0);
        CHECK(!f.call(store, "receipts", {{"session", sid}})["ok"]);
    }
}
// Recorded with streaming disabled. Each part contains length-prefixed VBR
// Opus packets. Transport blocks need not end on packet boundaries.
std::string vbr(int channels) {
    int error;
    std::unique_ptr<OpusEncoder, decltype(&opus_encoder_destroy)> encoder(
        opus_encoder_create(16000, channels, OPUS_APPLICATION_AUDIO, &error), opus_encoder_destroy);
    CHECK(encoder && error == OPUS_OK);
    std::string audio;
    for (int i = 0; i < 80; ++i) {
        std::array<opus_int16, 640> samples;
        for (size_t j = 0; j < samples.size(); ++j)
            samples[j] = int((j + i) % 40) * 800 - 16000;
        unsigned char packet[1275];
        const auto n = opus_encode(encoder.get(), samples.data(), 320, packet, sizeof(packet));
        CHECK(n > 0);
        audio += char(n);
        audio += char(n >> 8);
        audio.append(reinterpret_cast<const char *>(packet), n);
    }
    CHECK(audio.size() > 1024);
    return audio;
}

void uploadPreview(int channels) {
    Fixture f;
    Store store(f.config);
    auto g = f.issue(store);
    const auto one = vbr(channels), two = vbr(channels);
    const auto meta = Json{
        {"id", sid},
        {"size", one.size() + two.size()},
        {"channels", channels},
        {"files", 2},
        {"recording",
         false}}.dump();
    const Json list{{"include_live", true}, {"include_uploads", true}};
    Json query{{"session", sid}, {"scope_id", g.at("scope_id")}};
    auto rows = [&] { return f.call(store, "list", list).at("data"); };
    auto info = [&] { return f.call(store, "audio_info", query).at("data"); };
    auto ready = [&](int minMs) {
        for (int i = 0; i < 500; ++i) {
            auto result = info();
            if (result.at("state") == "ready" && result.at("duration_ms") >= minMs)
                return result;
            std::this_thread::sleep_for(std::chrono::milliseconds(10));
        }
        throw std::runtime_error("upload preview unavailable");
    };
    Json pinned;
    std::string before, id;
    {
        Receiver rx(store, g.at("handle"));
        CHECK(start(rx, g).status == Partial);
        CHECK(f.call(store, "live_set", {{"scope_id", g.at("scope_id")}, {"allowed", false}})["ok"]);
        CHECK(send(rx, Begin, 0, meta).status == Partial);
        CHECK(rows().size() == 1 && rows()[0]["uploading"] && rows()[0]["duration_ms"] == 0);
        CHECK(info()["state"] == "preparing");
        CHECK(f.call(store, "list")["data"].empty());
        CHECK(!f.call(store, "receipts", {{"session", sid}})["ok"]);
        complete(rx, 0, meta);
        CHECK(send(rx, Begin, 1, one).status == Partial);
        // Never expose a hole from the preallocated, out-of-order .part file.
        CHECK(send(rx, Data, 1, one, 256).status == Partial);
        CHECK(send(rx, Poll, 1, one).offset == 0);
        CHECK(info()["state"] == "preparing");
        CHECK(send(rx, Data, 1, one, 0).status == Partial);
        CHECK(send(rx, Poll, 1, one).offset == 512);
        auto st = ready(20);
        CHECK(st["live"] && st["uploading"] && st["channels"] == channels);
        CHECK(st["snapshot_bytes"] == st["bytes"] && st["audio_bytes"] <= 512);
        auto page = rows();
        CHECK(page.size() == 1 && page[0]["duration_ms"] == st["duration_ms"]);
        CHECK(!page[0]["streaming"] && !page[0].contains("committed_at"));
        auto catalog = mcp::tool(store, f.token, "list_recordings", Json::object()).at("recordings");
        CHECK(catalog.size() == 1 && catalog[0]["state"] == "uploading");
        id = catalog[0].at("id");
        auto clip = mcp::audio(store, f.token, id);
        pinned = query;
        pinned.update(Json{{"offset", 0},
                           {"length", st["bytes"]},
                           {"snapshot_bytes", st["bytes"]},
                           {"snapshot_id", st["snapshot_id"]}});
        before =
            unbase64(f.call(store, "audio_read", pinned).at("data").at("base64").get<std::string>());
        CHECK(before.size() == st["bytes"] && before.starts_with("RIFF") && before[22] == channels);
        CHECK(before.find_first_not_of('\0', 44) != std::string::npos);
        CHECK(unbase64(mcp::read(store, f.token, clip, 0, before.size())) == before);
        auto bad = pinned;
        bad["snapshot_bytes"] = before.size() + 4;
        CHECK(!f.call(store, "audio_read", bad)["ok"]);
        f.token = hex(randomBytes(32));
        CHECK(!f.call(store, "audio_read", pinned)["ok"]);
        f.token = f.owner;
    }
    Receiver rx(store, g.at("handle"));
    CHECK(start(rx, g).status == Partial);
    CHECK(send(rx, Begin, 1, one).offset == 512);
    for (size_t i = 512; i < one.size(); i += 256)
        CHECK(send(rx, Data, 1, one, i).status == Partial);
    CHECK(send(rx, Commit, 1, one).status == Stored);
    CHECK(ready(1600)["duration_ms"] == 1600);
    complete(rx, 2, two);
    CHECK(ready(3200)["duration_ms"] == 3200);
    CHECK(rows()[0]["audio_bytes"] == one.size() + two.size());
    CHECK(!f.call(store, "receipts", {{"session", sid}})["ok"]);
    auto read = [&] { return f.call(store, "audio_read", pinned).at("data").at("base64"); };
    CHECK(read() == base64(before));
    CHECK(rx.process({Finish, 9, sid, 0, 0, 0, Bytes("\0\2\0", 3)}).status == Stored);
    CHECK(read() == base64(before));
    CHECK(rows().size() == 1 && !rows()[0].contains("live"));
    CHECK(ready(3200)["duration_ms"] == 3200);
    auto archived = mcp::tool(store, f.token, "list_recordings", Json::object()).at("recordings");
    CHECK(archived.size() == 1 && archived[0]["id"] == id && archived[0].contains("uploaded_at"));
    CHECK(f.call(store, "revoke")["ok"]);
    CHECK(!f.call(store, "audio_read", pinned)["ok"]);
}

void failedUpload() {
    Fixture f;
    Store store(f.config);
    auto g = f.issue(store);
    Receiver rx(store, g.at("handle"));
    CHECK(start(rx, g).status == Partial);
    const auto audio = vbr(1);
    complete(
        rx, 0,
        Json{{"id", sid}, {"channels", 1}, {"size", audio.size()}, {"files", 1}, {"recording", false}}
            .dump());
    CHECK(send(rx, Begin, 1, audio).status == Partial);
    auto corrupt = audio;
    corrupt.back() ^= 1;
    for (size_t i = 0; i < corrupt.size(); i += 256)
        CHECK(send(rx, Data, 1, corrupt, i).status == Partial);
    Json query{{"scope_id", g.at("scope_id")}, {"session", sid}};
    auto ready = [&](int minMs) {
        for (int i = 0; i < 500; ++i) {
            auto reply = f.call(store, "audio_info", query).at("data");
            if (reply.at("state") == "ready" && reply.at("duration_ms") >= minMs)
                return reply;
            std::this_thread::sleep_for(std::chrono::milliseconds(10));
        }
        throw std::runtime_error("missing provisional WAV");
    };
    const auto untrusted = ready(20);
    auto pin = query;
    pin.update(Json{{"snapshot_id", untrusted["snapshot_id"]},
                    {"snapshot_bytes", untrusted["snapshot_bytes"]},
                    {"offset", 0},
                    {"length", 44}});
    CHECK(send(rx, Commit, 1, audio).status == BadHash);
    CHECK(!f.call(store, "audio_read", pin)["ok"]);
    CHECK(f.call(store, "audio_info", query).at("data").at("state") == "preparing");
    CHECK(!f.call(store, "receipts", {{"session", sid}})["ok"]);
    complete(rx, 1, audio);
    CHECK(ready(1600).at("snapshot_id") != untrusted.at("snapshot_id"));
    CHECK(!f.call(store, "audio_read", pin)["ok"]);
    auto path = basePath(g) + sid;
    auto entry = store.db.get(Uploads, path);
    entry["updated_at_ms"] = unixMillis() - 25 * 3600 * 1000;
    store.db.put(Uploads, path, entry);
    LiveRecording::purge(store);
    CHECK(store.db.get(Uploads, path).is_null());
    CHECK(!std::filesystem::exists(f.dir + "/" + path + "/upload.wav"));
    CHECK(std::filesystem::exists(f.dir + "/" + path + "/0001.opus"));
}

void liveArchive() {
    Fixture f;
    const Message open{LiveOpen, 2, sid, 0, 0, 0, Bytes("\1\1\x3e\x80\24\62\15\0", 8)};
    const std::string frame = std::string("\x50\0\x98", 3) + std::string(79, 0);
    std::string burst;
    for (int i = 0; i < 13; ++i)
        burst += frame;
    const Json list{{"include_live", true}};
    Json g, query;
    std::string id;
    {
        Store store(f.config);
        g = f.issue(store);
        Receiver live(store, g.at("handle"));
        CHECK(start(live, g).status == Partial);
        CHECK(f.call(store, "live_set", {{"scope_id", g["scope_id"]}, {"allowed", true}})["ok"]);
        CHECK(live.process(open).status == Partial);
        CHECK(f.call(store, "list", {{"include_live", true}, {"include_uploads", true}})
                  .at("data").at(0).at("duration_ms") == 0);
        CHECK(f.call(store, "audio_info", {{"session", sid}, {"scope_id", g["scope_id"]}})
                  .at("data").at("state") == "preparing");
        CHECK(live.process({LiveData, 3, sid, 13, 0, 1, burst}).status == Partial);
        auto page = f.call(store, "list", list);
        CHECK(page["ok"] && page["data"].size() == 1);
        auto entry = page["data"][0];
        CHECK(entry["live"] && entry["streaming"] && entry["duration_ms"] == 260);
        CHECK(!entry.contains("committed_at") && !entry.contains("files"));
        CHECK(f.call(store, "list")["data"].empty());
        CHECK(!f.call(store, "receipts", {{"session", sid}})["ok"]);
        query = {{"session", sid}, {"scope_id", g["scope_id"]}};
        auto info = f.call(store, "audio_info", query).at("data");
        CHECK(info["state"] == "ready" && info["live"] && info["bytes"] == 44 + 13 * 640);
        query.update(Json{{"offset", 0}, {"length", 100000 - 2000}, {"snapshot_bytes", info["bytes"]},
                          {"snapshot_id", info.at("snapshot_id")}});
        auto rows = mcp::tool(store, f.token, "list_recordings", Json::object()).at("recordings");
        CHECK(rows.size() == 1 && rows[0]["live"] && rows[0]["duration_ms"] == 260);
        id = rows[0].at("id");
        auto pin = mcp::audio(store, f.token, id);
        CHECK(live.process({LiveData, 4, sid, 13, 0, 14, burst}).status == Partial);
        auto wav = unbase64(f.call(store, "audio_read", query).at("data").at("base64").get<std::string>());
        CHECK(wav.size() == 44 + 13 * 640 && wav.substr(0, 4) == "RIFF");
        CHECK(uint8_t(wav[41]) == 32 && uint8_t(wav[40]) == 128);
        CHECK(unbase64(mcp::read(store, f.token, pin, 0, wav.size())) == wav);
        auto chunk = mcp::tool(store, f.token, "download_audio", {{"recording_id", id}, {"offset", wav.size()}});
        CHECK(chunk["live"] && chunk["bytes"] == 44 + 26 * 640 && chunk["duration_ms"] == 520);
        CHECK(unbase64(chunk["base64"].get<std::string>()).size() == 13 * 640);
        f.token = hex(randomBytes(32));
        CHECK(!f.call(store, "audio_read", query)["ok"]);
        CHECK(mcp::tool(store, f.token, "list_recordings", Json::object()).at("recordings").empty());
        f.token = f.owner;
    }
    Store store(f.config);
    Receiver live(store, g.at("handle"));
    CHECK(start(live, g).status == Partial);
    CHECK(live.process(open).status == Partial);
    // Duplicate after reconnect, one dropped frame, then another batch.
    CHECK(live.process({LiveData, 4, sid, 13, 0, 14, burst}).status == Partial);
    CHECK(live.process({LiveData, 5, sid, 13, 0, 28, burst}).status == Partial);
    CHECK(live.process({LiveClose, 6, sid, 0, 0, 0, {}}).status == Partial);
    auto entry = f.call(store, "list", list).at("data").at(0);
    CHECK(entry["live"] && !entry["streaming"] && entry["duration_ms"] == 780 && entry["missing_frames"] == 1);
    CHECK(f.call(store, "list")["data"].empty());
    Receiver rx(store, g.at("handle"));
    CHECK(start(rx, g).status == Partial);
    const auto first = burst + burst, second = frame + burst;
    complete(rx, 0, Json{{"id", sid}, {"size", first.size() + second.size()}, {"channels", 1},
                         {"files", 2}, {"recording", false}}.dump());
    auto ack = send(rx, Begin, 1, first);
    CHECK(ack.status == Partial && ack.offset == first.size());
    CHECK(send(rx, Commit, 1, first).status == Stored);
    CHECK(store.db.get(Files, basePath(g) + sid + "/0001.opus").at("live_bytes") == first.size());
    ack = send(rx, Begin, 2, second);
    CHECK(ack.status == Partial && ack.offset == 0 && ack.mask == 0x1e);
    // Resuming a saved bitmap must preserve how many bytes came from live
    // data. A retransmission of the hole never counts twice.
    Receiver resume(store, g.at("handle"));
    CHECK(start(resume, g).status == Partial);
    CHECK(send(rx, Data, 2, second, 0).status == Revoked);
    CHECK(send(resume, Begin, 2, second).mask == 0x1e);
    CHECK(send(resume, Data, 2, second, 0).status == Partial);
    CHECK(send(resume, Data, 2, second, 0).status == Partial);
    CHECK(send(resume, Commit, 2, second).status == Stored);
    CHECK(store.db.get(Files, basePath(g) + sid + "/0002.opus").at("live_bytes") == second.size() - 256);
    Message finish{Finish, 7, sid, 0, 0, 0, Bytes("\0\2\1", 3)};
    CHECK(resume.process(finish).status == Invalid);
    CHECK(f.call(store, "list")["data"].empty());
    complete(resume, Marks, Bytes("BMRK\0\0", 6));
    CHECK(resume.process(finish).status == Stored);
    CHECK(f.call(store, "list", list)["data"].size() == 1);
    CHECK(!f.call(store, "list", list)["data"][0].contains("live"));
    CHECK(f.call(store, "receipts", {{"session", sid}})["data"].size() == 4);
    auto rows = mcp::tool(store, f.token, "list_recordings", Json::object()).at("recordings");
    CHECK(rows.size() == 1 && rows[0].at("id") == id && rows[0].contains("uploaded_at"));
    CHECK(f.call(store, "audio_read", query)["ok"]); // snapshot can finish across publication
    CHECK(!std::filesystem::exists(f.dir + "/" + basePath(g) + sid + "/live.opus.part"));
    Receiver late(store, g.at("handle"));
    CHECK(start(late, g).status == Partial && late.process(open).status == Conflict);
}

void stream() {
    Fixture f;
    Store store(f.config);
    auto g = f.issue(store);
    Receiver rx(store, g.at("handle"));
    CHECK(start(rx, g).status == Partial);
    Message open{LiveOpen, 2, sid, 0, 0, 0, Bytes("\1\1\x3e\x80\24\62\15\0", 8)};
    CHECK(f.call(store, "live_status")["data"]["allowed"]);
    Json args{{"scope_id", g["scope_id"]}, {"allowed", false}};
    CHECK(f.call(store, "live_set", args)["ok"]);
    CHECK(rx.process(open).status == Revoked);
    args["allowed"] = true;
    CHECK(f.call(store, "live_set", args)["ok"]);
    CHECK(rx.process(open).status == Partial);
    std::string frame = std::string("\x50\0\x98", 3) + std::string(79, 0);
    Message data{LiveData, 3, sid, 1, 0, 1, frame};
    CHECK(rx.process(data).status == Partial);
    CHECK(rx.process(data).status == Partial);
    CHECK(rx.process({LivePoll, 4, sid, 1, 0, 1, {}}).mask == 1);
    auto st = f.call(store, "live_status").at("data");
    CHECK(st["streaming"] && st["received_frames"] == 1 && st["duplicates"] == 1);
    CHECK(st["complete_batches"] == 1 && st["last_batch_sha256"] == sha256(frame));
    CHECK(send(rx, Begin, 1, "audio").status == Invalid);
    args["allowed"] = false;
    CHECK(f.call(store, "live_set", args)["ok"]);
    CHECK(rx.process(data).status == Revoked);
    CHECK(f.call(store, "live_status")["data"]["received_frames"] == 0);
    CHECK(f.call(store, "list")["data"].empty());
    auto rotated = f.issue(store, g.at("scope_id"));
    Receiver next(store, rotated.at("handle"));
    CHECK(start(next, rotated).status == Partial);
    CHECK(!f.call(store, "live_status")["data"]["allowed"]);
    CHECK(next.process(open).status == Revoked);
}
} // namespace
void sharedRecorder() {
    Fixture f;
    f.config.maxDevices = 1;
    const auto first = f.token;
    const auto second = hex(randomBytes(32));
    std::string scope, handle;
    {
        Store store(f.config);
        auto g = f.issue(store);
        scope = g.at("scope_id");
        handle = g.at("handle");
        Receiver initial(store, handle);
        CHECK(start(initial, g).status == Partial);
        CHECK(store.db.phoneCount(f.device) == 1);
        CHECK(basePath(g) == "recordings/" + f.device + "/" + scope + "/");
        // Each phone proves possession of the current recorder, without
        // replacing the device grant or creating another audio directory.
        const Json args{{"scope_id", scope}};
        for (int i = 2; i <= 5; ++i) {
            f.token = i == 2 ? second : hex(randomBytes(32));
            CHECK(f.call(store, "list").at("error") == "unauthorized");
            CHECK(f.call(store, "link_begin", {{"scope_id", std::string(32, 'a')}})["ok"] == false);
            const auto begin = f.call(store, "link_begin", args).at("data");
            Json finish{{"ticket", begin.at("ticket")}};
            CHECK(f.call(store, "link_finish", finish).at("error") == "verification_pending");
            const auto current = f.token;
            f.token = hex(randomBytes(32));
            CHECK(!f.call(store, "link_finish", finish).at("ok"));
            f.token = current;
            Receiver validation(store, handle);
            CHECK(start(validation, g).status == Partial);
            CHECK(f.call(store, "link_finish", finish).at("data").at("phone_count") == i);
            CHECK(f.call(store, "grant_status").at("data").at("scope_id") == scope);
            CHECK(f.call(store, "list").at("data").empty());
            CHECK(f.call(store, "link_begin", args)["data"]["linked"] == true);
            CHECK(store.db.phoneCount(f.device) == i);
        }
        f.token = hex(randomBytes(32));
        CHECK(f.call(store, "link_begin", args).at("error") == "phone_limit");
        CHECK(!f.call(store, "revoke").at("ok"));
        CHECK(!store.psk(handle).empty());
    }
    {
        Store store(f.config);
        CHECK(store.db.phoneCount(f.device) == 5);
        f.token = first;
        CHECK(f.call(store, "revoke").at("data").at("released") == false);
        CHECK(!f.call(store, "list").at("ok"));
        CHECK(!store.psk(handle).empty());
        CHECK(store.db.phoneCount(f.device) == 4);
        f.token = second;
        CHECK(f.call(store, "list").at("data").empty());
        CHECK(f.issue(store, scope)["scope_id"] == scope);
        CHECK(store.db.phoneCount(f.device) == 4);
    }
}

int main() {
    uploadPreview(1);
    uploadPreview(2);
    failedUpload();
    sharedRecorder();
    archive();
    corruptOrDelayed();
    stream();
    liveHashMismatch();
    liveArchive();
}
