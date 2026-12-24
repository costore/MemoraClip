// SPDX-License-Identifier: Apache-2.0
#include "ingest/live.h"
#include "ingest/protocol.h"

#include <algorithm>
#include <array>

namespace clip {
namespace {
constexpr size_t Header = 44;
constexpr int64_t MaxIdleMs = 24 * 60 * 60 * 1000, ReadGraceMs = 10 * 60 * 1000;
} // namespace

bool liveFrame(Bytes frame) {
    return frame.size() == LiveFrameBytes && frame[0] == 80 && frame[1] == 0 &&
           (uint8_t(frame[2]) == 0x98 || uint8_t(frame[2]) == 0xb8);
}

// A live capture can remain playable while the archive fills missing blocks.
// Keep its longer prefix until the complete, ordered upload catches up.
Json selectPreview(const Json &live, const Json &upload) {
    if (upload.is_null() || upload.contains("retired_at_ms"))
        return live;
    if (live.is_null() || live.contains("retired_at_ms") || live.at("frames") == 0 ||
        live.at("frames").get<uint64_t>() * LivePcmBytes <=
            upload.at("pcm_bytes").get<uint64_t>() / upload.at("channels").get<unsigned>())
        return upload;
    auto chosen = live;
    chosen["uploading"] = true;
    chosen["updated_at_ms"] = upload.at("updated_at_ms");
    return chosen;
}

Json previewEntry(const Json &row) {
    const auto updated = row.at("updated_at_ms").get<int64_t>();
    const auto age = unixMillis() - updated;
    const bool fromFile = row.contains("pcm_bytes");
    const bool uploading = fromFile || row.value("uploading", false);
    Json entry{{"session", row.at("session")},
               {"live", true},
               {"updated_at_ms", updated},
               {"streaming", !uploading && !row.at("ended").get<bool>() && age >= 0 && age <= 3500}};
    if (uploading) {
        entry["uploading"] = true;
        if (age >= 60000)
            entry["waiting"] = true;
    }
    if (fromFile) {
        const auto samples =
            row.at("pcm_bytes").get<uint64_t>() / (2 * row.at("channels").get<unsigned>());
        entry.update({{"duration_ms", samples * 1000 / 16000},
                      {"audio_bytes", row.at("audio_bytes")},
                      {"missing_frames", 0}});
    } else {
        const auto frames = row.at("frames").get<uint32_t>();
        entry.update({{"duration_ms", frames * 20ULL}, {"audio_bytes", frames * LiveFrameBytes},
                      {"missing_frames", row.at("through").get<uint32_t>() - frames}});
    }
    return entry;
}

LiveRecording::LiveRecording(Store &store, const std::string &path)
    : db_(store.db), path_(path), dir_(store.config.root, path, true),
      spool_(dir_.open("live.opus.part", true)), wav_(dir_.open("live.wav", true)),
      row_(db_.get(LiveSessions, path)) {
    int err;
    decoder_.reset(opus_decoder_create(16000, 1, &err));
    require(decoder_ && err == OPUS_OK);
    if (row_.is_null() || wav_.size() < Header + row_.at("frames").get<size_t>() * LivePcmBytes) {
        // Never attribute stale bytes or a missing preview to a new snapshot.
        if (row_.is_null())
            spool_.resize(0);
        wav_.resize(0);
        wav_.write(waveHeader(0, 1), 0);
        row_ = {{"session", path.substr(path.rfind('/') + 1)},
                {"frames", 0},
                {"through", 0},
                {"ended", false},
                {"updated_at_ms", unixMillis()},
                {"snapshot_id", hex(randomBytes(12))}};
        dir_.sync();
        db_.put(LiveSessions, path_, row_);
    } else {
        const auto pcm = row_.at("frames").get<size_t>() * LivePcmBytes;
        // A crash between appending samples and advancing SQLite can leave a tail.
        wav_.resize(Header + pcm);
        wav_.write(waveHeader(pcm, 1), 0);
    }
}

void LiveRecording::save(uint32_t first, Bytes packets) {
    const size_t offset = (first - 1ULL) * LiveFrameBytes;
    // Sparse holes are zero. A packet repeated across DTLS connections cannot
    // replace bytes that may already underlie a published preview.
    if (const auto end = spool_.size(); offset < end) {
        const auto previous = spool_.read(std::min(packets.size(), end - offset), offset);
        for (size_t i = 0; i + LiveFrameBytes <= previous.size(); i += LiveFrameBytes) {
            const auto frame = Bytes(previous).substr(i, LiveFrameBytes);
            require(!liveFrame(frame) || frame == packets.substr(i, LiveFrameBytes));
        }
    }
    spool_.write(packets, offset);
}

void LiveRecording::publish(const Burst &b, bool skipGaps, bool ended) {
    auto through = row_.at("through").get<uint32_t>();
    const auto frames = row_.at("frames").get<size_t>();
    std::string pcm;
    pcm.reserve(b.count * LivePcmBytes);
    for (uint32_t i = 0; i < b.count; ++i) {
        const uint32_t number = b.first + i;
        if (number <= through)
            continue;
        if (!(b.bits & (1U << (i / 13)))) {
            if (!skipGaps)
                break; // allow a reordered or retransmitted packet to fill this gap
            continue;
        }
        if (number != lastDecoded_ + 1)
            opus_decoder_ctl(decoder_.get(), OPUS_RESET_STATE);
        std::array<opus_int16, 320> samples;
        auto src = reinterpret_cast<const unsigned char *>(b.data.data() + i * LiveFrameBytes + 2);
        if (opus_decode(decoder_.get(), src, 80, samples.data(), samples.size(), 0) != 320) {
            lastDecoded_ = 0;
            continue;
        }
        through = lastDecoded_ = number;
        for (auto sample : samples) {
            pcm += char(sample);
            pcm += char(uint16_t(sample) >> 8);
        }
    }
    if (pcm.empty() && (!ended || row_.at("ended").get<bool>()))
        return;
    Json next = row_;
    if (!pcm.empty()) {
        const auto position = frames * LivePcmBytes;
        spool_.sync();
        wav_.write(pcm, Header + position);
        wav_.write(waveHeader(position + pcm.size(), 1), 0);
        wav_.sync();
        next["updated_at_ms"] = unixMillis();
        next["frames"] = frames + pcm.size() / LivePcmBytes;
        next["through"] = through;
    }
    next["ended"] = ended;
    db_.put(LiveSessions, path_, next);
    row_ = std::move(next);
}

void LiveRecording::finish(Store &store, const std::string &path) {
    // Both WAVs can have open players. A receipt hides them from new opens.
    bool hasLive = false;
    store.db.transaction([&] {
        for (auto bucket : {LiveSessions, Uploads}) {
            auto row = store.db.get(bucket, path);
            if (!row.is_null()) {
                hasLive |= bucket == LiveSessions;
                row["retired_at_ms"] = unixMillis();
                store.db.put(bucket, path, row);
            }
        }
    });
    if (!hasLive)
        return;
    Directory dir(store.config.root, path, false);
    dir.remove("live.opus.part");
    dir.sync();
}

void LiveRecording::purge(Store &store, const std::string &prefix, bool liveOnly) {
    const auto now = unixMillis();
    auto stale = [&](const Json &row) {
        return !prefix.empty() || (row.contains("retired_at_ms")
                                       ? now - row.at("retired_at_ms").get<int64_t>() >= ReadGraceMs
                                       : now - row.at("updated_at_ms").get<int64_t>() >= MaxIdleMs);
    };
    std::vector<std::pair<Bytes, std::string>> expired;
    for (auto bucket : {LiveSessions, Uploads}) {
        if (liveOnly && bucket != LiveSessions)
            continue;
        store.db.scan(bucket, prefix, prefix + "\x7f", [&](Bytes key, const Json &row) {
            if (stale(row))
                expired.emplace_back(bucket, key);
        });
    }
    for (const auto &[bucket, path] : expired) {
        // Only derived preview files in a validated recording directory are disposable.
        if (path.size() != 11 + 16 + 1 + 32 + 1 + 14 || !path.starts_with("recordings/") ||
            path[27] != '/' || path[60] != '/' || !isHex(path.substr(11, 16), 16) ||
            !isHex(path.substr(28, 32), 32) || !sessionId(path.substr(61)))
            continue;
        try {
            store.db.transaction([&] {
                const auto row = store.db.get(bucket, path);
                if (row.is_null() || !stale(row))
                    return;
                Directory dir(store.config.root, path, false);
                if (bucket == LiveSessions) {
                    dir.remove("live.opus.part");
                    dir.remove("live.wav");
                } else {
                    dir.remove("upload.wav");
                }
                dir.sync();
                store.db.erase(bucket, path);
            });
        } catch (const std::exception &) {
            // Retry a failed unlink on the next sweep.
        }
    }
}
} // namespace clip
