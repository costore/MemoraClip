// SPDX-License-Identifier: Apache-2.0
#include "common/test.h"

#include <chrono>
#include <opus.h>

using namespace clip;
using namespace std::chrono_literals;

namespace {
std::string tone() {
    int err = 0;
    auto *enc = opus_encoder_create(16000, 1, OPUS_APPLICATION_VOIP, &err);
    CHECK(enc && !err);
    std::string out;
    for (int frame = 0; frame < 8; ++frame) {
        opus_int16 pcm[320];
        for (int i = 0; i < 320; ++i)
            pcm[i] = (i % 40) * 800 - 16000;
        unsigned char bytes[1275];
        auto n = opus_encode(enc, pcm, 320, bytes, sizeof(bytes));
        CHECK(n > 0);
        out += char(n);
        out += char(n >> 8);
        out.append(reinterpret_cast<char *>(bytes), n);
    }
    opus_encoder_destroy(enc);
    return out;
}
} // namespace

int main() {
    Fixture f;
    Store store(f.config);
    const std::string sid = "20261222121212", scope = std::string(32, 'c');
    const std::string tail = f.device + "/" + scope + "/" + sid;
    const std::string session = "recordings/" + tail;
    auto folder = f.dir + "/" + session;
    std::filesystem::create_directories(folder);
    auto save = [&](uint16_t i, Bytes data) {
        std::ofstream(folder + "/" + filename(i), std::ios::binary) << data;
        store.db.put(Files, session + "/" + filename(i),
                     {{"committed", true}, {"sha256", sha256(data)}, {"bytes", data.size()}});
    };
    save(0,
         Json{{"channels", 1}, {"sample_rate", 16000}, {"files", 2}, {"id", sid}, {"recording", false}}
             .dump());
    save(1, tone());
    save(2, tone());
    auto get = [&](const Json &cmd) { return store.playback.serve(store.db, session, cmd); };
    Json info{{"cmd", "audio_info"}};
    bool denied = false;
    try {
        get(info);
    } catch (const RequestError &) {
        denied = true;
    }
    CHECK(denied);
    const Json receipt{{"session", sid}, {"files", 2}, {"committed_at", unixTime()}};
    store.db.put(Sessions, session, receipt);
    auto wait = [&]() {
        for (int i = 0; i < 500; ++i) {
            auto st = get(info);
            if (st.at("state") == "ready")
                return st;
            std::this_thread::sleep_for(10ms);
        }
        throw std::runtime_error("no playback");
    };
    // The conversion itself publishes the duration, without an audio_info call.
    store.playback.prepare(store.db, session);
    const auto path = f.dir + "/playback/" + tail + "/playback.wav";
    for (int i = 0; i < 500 && !std::filesystem::exists(path); ++i)
        std::this_thread::sleep_for(10ms);
    CHECK(std::filesystem::exists(path));
    auto expected = receipt;
    expected["duration_ms"] = 320;
    CHECK(store.db.get(Sessions, session) == expected);
    // A pre-existing WAV with no duration is repaired on the first metadata read.
    store.db.put(Sessions, session, receipt);
    auto st = wait();
    CHECK(st.at("bytes") == 44 + 16 * 320 * 2 && st.at("content_type") == "audio/wav");
    auto base = session.substr(0, session.size() - sid.size());
    CHECK(store.db.get(Sessions, session) == expected);
    CHECK(store.recordingPage(base, ":", 1, true).at(0).at("duration_ms") == 320);
    std::string wav;
    for (size_t off = 0; off < st.at("bytes").get<size_t>(); off += 800) {
        auto chunk = get({{"cmd", "audio_read"}, {"offset", off}, {"length", 800u}});
        CHECK(chunk.at("offset") == off);
        wav += unbase64(chunk.at("base64").get<std::string>());
    }
    CHECK(wav.size() == 44 + 16 * 320 * 2 && wav.starts_with("RIFF") && wav.substr(8, 4) == "WAVE");
    CHECK(wav.substr(36, 4) == "data" && wav[22] == 1 && wav[34] == 16);
    CHECK(wav.find_first_not_of('\0', 44) < 44 + 8 * 320 * 2);
    CHECK(wav.find_first_not_of('\0', 44 + 8 * 320 * 2) != std::string::npos);
    CHECK(std::filesystem::remove(path));
    {
        Store restarted(f.config);
        CHECK(restarted.recordingPage(base, ":", 1, false).at(0).at("duration_ms") == 320);
        CHECK(!std::filesystem::exists(path));
    }
    CHECK(wait().at("bytes") == wav.size());
    CHECK(std::filesystem::file_size(path) == wav.size());
    CHECK(std::filesystem::remove(path));
    save(2, "invalid");
    bool bad = false;
    try {
        wait();
    } catch (const RequestError &e) {
        bad = std::string(e.what()) == "audio_unavailable";
    }
    CHECK(bad && !std::filesystem::exists(path));
}
