// SPDX-License-Identifier: Apache-2.0
#include "playback/audio.h"
#include "control/store.h"
#include "ingest/live.h"
#include "playback/decoder.h"
#include "storage/files.h"

#include <algorithm>
#include <filesystem>

namespace clip {
namespace {
namespace fs = std::filesystem;
constexpr size_t Header = 44, MaxRead = 96 * 1024;
constexpr uint64_t CacheLimit = 4ULL << 30;
constexpr int Rate = 16000;
uint32_t le32(Bytes b) {
    return uint8_t(b[0]) | (uint32_t(uint8_t(b[1])) << 8) | (uint32_t(uint8_t(b[2])) << 16) |
           (uint32_t(uint8_t(b[3])) << 24);
}
} // namespace
std::string waveHeader(uint32_t pcm, int channels) {
    std::string header;
    auto little = [&](uint32_t n, int count) {
        for (int i = 0; i < count; ++i) {
            header += char(n);
            n >>= 8;
        }
    };
    header += "RIFF";
    little(pcm + 36, 4);
    header += "WAVEfmt ";
    little(16, 4);
    little(1, 2);
    little(channels, 2);
    little(Rate, 4);
    little(Rate * channels * 2, 4);
    little(channels * 2, 2);
    little(16, 2);
    header += "data";
    little(pcm, 4);
    return header;
}

Playback::Playback(const std::string &dir)
    : root_(dir), worker_([this](std::stop_token stop) { run(stop); }) {}
Playback::~Playback() {
    {
        std::lock_guard lock(mutex_);
        worker_.request_stop();
    }
    wake_.notify_all();
}

std::string Playback::path(const std::string &session) const {
    require(session.starts_with("recordings/") &&
            sessionId(Bytes(session).substr(session.rfind('/') + 1)));
    return "playback/" + session.substr(11);
}
void Playback::prepare(const Database &db, const std::string &session) {
    auto rec = db.get(Sessions, session);
    require(!rec.is_null(), "denied");
    Directory dir(root_, path(session), true);
    if (dir.exists("playback.wav"))
        return;
    {
        std::lock_guard lock(mutex_);
        if (pending_.contains(session))
            return;
        require(!failed_.contains(session), "audio_unavailable");
        require(todo_.size() < 32, "busy");
    }
    Task task{session, {}};
    auto count = rec.at("files").get<unsigned>();
    require(count > 0 && count <= 9999, "audio_unavailable");
    for (unsigned i = 0; i <= count; ++i) {
        auto f = db.get(Files, session + "/" + filename(i));
        require(!f.is_null() && f.at("committed") == true, "audio_unavailable");
        task.files.push_back(std::move(f));
    }
    {
        std::lock_guard lock(mutex_);
        if (!pending_.insert(session).second)
            return;
        todo_.push_back(std::move(task));
    }
    wake_.notify_one();
}

namespace {
uint8_t waveChannels(const File &file, uint64_t size) {
    require(size > Header && size <= CacheLimit, "audio_unavailable");
    auto header = file.read(Header);
    const auto channels = uint8_t(header[22]);
    require((channels == 1 || channels == 2) && le32(Bytes(header).substr(40)) == size - Header &&
                header == waveHeader(size - Header, channels),
            "audio_unavailable");
    return channels;
}

uint32_t milliseconds(uint64_t bytes, int channels) {
    return (bytes - Header) * 1000 / (2 * channels * Rate);
}

// Duration belongs to the verified recording, even after its WAV is evicted.
// Never resurrect a missing receipt or replace its other fields.
void saveDuration(Database &db, const std::string &session, uint32_t duration) {
    db.transaction([&] {
        auto receipt = db.get(Sessions, session);
        if (receipt.is_null() || receipt.value("duration_ms", 0u) == duration)
            return;
        receipt["duration_ms"] = duration;
        db.put(Sessions, session, receipt);
    });
}

Json servePreview(const std::string &root, const Database &db, const std::string &session,
                  const Json &cmd, bool liveAllowed) {
    const auto live = liveAllowed ? db.get(LiveSessions, session) : Json(nullptr);
    const auto upload = db.get(Uploads, session);
    const bool pinned = cmd.contains("snapshot_bytes") || cmd.contains("snapshot_id");
    Json row;
    if (pinned) {
        require(cmd.contains("snapshot_id") && cmd.contains("snapshot_bytes") &&
                    cmd.at("snapshot_bytes").is_number_unsigned(),
                "snapshot_changed");
        for (auto *candidate : {&live, &upload})
            if (!candidate->is_null() && cmd.at("snapshot_id") == candidate->at("snapshot_id"))
                row = *candidate;
        require(!row.is_null(), "snapshot_changed");
    } else {
        row = selectPreview(live, upload);
        require(!row.is_null() && !row.contains("retired_at_ms"), "denied");
    }
    const bool fromArchive = row.contains("pcm_bytes");
    const auto channels = fromArchive ? row.at("channels").get<int>() : 1;
    require(channels == 1 || channels == 2, "audio_unavailable");
    const uint64_t available = Header + (fromArchive ? row.at("pcm_bytes").get<uint64_t>()
                                                     : row.at("frames").get<uint64_t>() * LivePcmBytes);
    if (available == Header && !pinned && cmd.at("cmd") == "audio_info")
        return {{"state", "preparing"}};
    uint64_t size = available;
    if (pinned) {
        size = cmd.at("snapshot_bytes").get<uint64_t>();
        const auto unit = fromArchive ? size_t(2 * channels) : LivePcmBytes;
        require(size > Header && size <= available && (size - Header) % unit == 0);
    }
    auto file = Directory(root, session, false).open(fromArchive ? "upload.wav" : "live.wav");
    require(size > Header && file.size() >= size && available <= UINT32_MAX, "audio_unavailable");
    if (cmd.at("cmd") == "audio_info") {
        auto info = previewEntry(row);
        info.update({{"state", "ready"},
                     {"content_type", "audio/wav"},
                     {"sample_rate", Rate},
                     {"channels", channels},
                     {"bytes", size},
                     {"available_bytes", available},
                     {"snapshot_id", row.at("snapshot_id")},
                     {"snapshot_bytes", size},
                     {"duration_ms", milliseconds(size, channels)}});
        return info;
    }
    require(cmd.at("offset").is_number_unsigned() && cmd.at("length").is_number_unsigned());
    const auto offset = cmd.at("offset").get<uint64_t>(), n = cmd.at("length").get<uint64_t>();
    require(offset < size && n && n <= MaxRead);
    auto data = file.read(std::min(n, size - offset), offset);
    // Even a header split over several range requests must report the length
    // selected at audio_info, while the file on disk can continue to grow.
    if (offset < Header) {
        const auto bytes = std::min<size_t>(Header - offset, data.size());
        data.replace(0, bytes, waveHeader(size - Header, channels), offset, bytes);
    }
    return {{"state", "ready"}, {"offset", offset}, {"base64", base64(data)}};
}
} // namespace

Json Playback::serve(Database &db, const std::string &session, const Json &cmd, bool liveAllowed) {
    const auto receipt = db.get(Sessions, session);
    if (cmd.contains("snapshot_bytes") || cmd.contains("snapshot_id") || receipt.is_null()) {
        return servePreview(root_, db, session, cmd, liveAllowed);
    }
    prepare(db, session);
    Directory dir(root_, path(session), false);
    if (!dir.exists("playback.wav"))
        return {{"state", "preparing"}};
    auto file = dir.open("playback.wav");
    const auto size = file.size();
    const auto channels = waveChannels(file, size);
    if (cmd.at("cmd") == "audio_info") {
        const auto duration = milliseconds(size, channels);
        if (!receipt.contains("duration_ms"))
            saveDuration(db, session, duration);
        return {{"state", "ready"},
                {"bytes", size},
                {"content_type", "audio/wav"},
                {"sample_rate", Rate},
                {"channels", channels},
                {"duration_ms", duration}};
    }
    require(cmd.at("offset").is_number_unsigned() && cmd.at("length").is_number_unsigned());
    auto offset = cmd.at("offset").get<uint64_t>(), n = cmd.at("length").get<uint64_t>();
    require(offset < size && n && n <= MaxRead);
    return {{"state", "ready"},
            {"offset", offset},
            {"base64", base64(file.read(std::min<size_t>(n, size - offset), offset))}};
}

void Playback::run(std::stop_token stop) {
    while (!stop.stop_requested()) {
        Task task;
        {
            std::unique_lock lock(mutex_);
            wake_.wait(lock, [&] { return stop.stop_requested() || !todo_.empty(); });
            if (stop.stop_requested())
                return;
            task = std::move(todo_.front());
            todo_.pop_front();
        }
        bool ok = false;
        try {
            convert(task, stop);
            ok = true;
            trim();
        } catch (const std::exception &) {
            // A broken source cannot change the upload receipt or publish a
            // partial WAV. Keep diagnostics independent of private identifiers.
        }
        std::lock_guard lock(mutex_);
        pending_.erase(task.session);
        if (!ok) {
            if (failed_.size() >= 256)
                failed_.erase(failed_.begin());
            failed_.insert(task.session);
        }
    }
}

void Playback::convert(const Task &task, std::stop_token stop) {
    Directory src(root_, task.session, false), dst(root_, path(task.session), false);
    auto verified = [&](size_t i) {
        auto file = src.open(filename(i));
        const auto &meta = task.files.at(i);
        auto n = meta.at("bytes").get<size_t>();
        require(n && n <= (i ? 64U << 20 : 4096U) && file.size() == n);
        auto data = file.read(n);
        require(meta.at("sha256") == sha256(data));
        return data;
    };
    auto metadata = parseJson(verified(0));
    int channels = metadata.at("channels").get<int>();
    RecordingDecoder decoder(channels);
    dst.remove("playback.part");
    auto wav = dst.open("playback.part", true, true);
    try {
        size_t pos = Header;
        std::string buffer;
        buffer.reserve(128 * 1024);
        auto flush = [&]() {
            require(pos + buffer.size() <= CacheLimit);
            wav.write(buffer, pos);
            pos += buffer.size();
            buffer.clear();
        };
        for (size_t i = 1; i < task.files.size(); ++i) {
            auto data = verified(i);
            Bytes frames(data);
            while (!frames.empty()) {
                require(!stop.stop_requested() && decoder.decode(frames, buffer));
                if (buffer.size() >= 96 * 1024)
                    flush();
            }
        }
        flush();
        require(pos > Header);
        wav.write(waveHeader(pos - Header, channels), 0);
        wav.sync();
        wav.close();
        // Transcoding runs off the libhv loop. Use a short-lived connection,
        // never the event loop's handle. Make the duration visible by the
        // time the complete file can be opened.
        try {
            Database metadata(root_);
            saveDuration(metadata, task.session, milliseconds(pos, channels));
        } catch (const std::exception &) {
            // A later audio_info can fill in missing metadata from the WAV.
        }
        dst.publish("playback.part", "playback.wav");
    } catch (...) {
        dst.remove("playback.part");
        throw;
    }
}

// Only derived playback files are evictable. The original sessions are
// outside this tree and the worker never follows directory symlinks.
void Playback::trim() {
    std::vector<std::pair<fs::file_time_type, fs::path>> files;
    uint64_t total = 0;
    for (const auto &entry : fs::recursive_directory_iterator(fs::path(root_) / "playback")) {
        if (entry.path().filename() != "playback.wav" || entry.is_symlink() || !entry.is_regular_file())
            continue;
        files.emplace_back(entry.last_write_time(), entry.path());
        total += entry.file_size();
    }
    if (total <= CacheLimit)
        return;
    std::sort(files.begin(), files.end());
    for (const auto &[time, file] : files) {
        if (total <= CacheLimit)
            break;
        auto size = fs::file_size(file);
        if (fs::remove(file))
            total -= size;
    }
}
} // namespace clip
