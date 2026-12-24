// SPDX-License-Identifier: Apache-2.0
#include "ingest/archive.h"

#include <algorithm>
#include <chrono>
#include <cstring>

namespace clip {
namespace {
using Clock = std::chrono::steady_clock;
int64_t elapsed(Clock::time_point start) {
    return std::chrono::duration_cast<std::chrono::microseconds>(Clock::now() - start).count();
}
} // namespace

Archive::Archive(Store &s, const Json &grant, const Receiver &rx)
    : store_(s), receiver_(rx), base_(basePath(grant)) {}
Archive::~Archive() {
    // A failed checkpoint can lose advisory progress, never a durable receipt.
    try {
        checkpoint();
    } catch (const std::exception &) {
    }
}
uint32_t Archive::Transfer::count() const { return (total - 1) / block + 1; }
bool Archive::Transfer::has(uint32_t n) const { return uint8_t(bits.at(n / 8)) & (1U << (n % 8)); }
void Archive::Transfer::advance() {
    while (first < count() && has(first))
        ++first;
}
Ack Archive::Transfer::progress() const {
    if (committed)
        return {Stored, total};
    if (first == count())
        return {Partial, total};
    Ack ack{Partial, first * block};
    for (uint32_t i = 0; i < 32 && first + i < count(); ++i)
        if (has(first + i))
            ack.mask |= 1U << i;
    return ack;
}
Json Archive::Transfer::record() const {
    Json row{{"sha256", digest}, {"bytes", total}, {"block", block}, {"committed", committed},
             {"live_bytes", liveBytes}};
    if (!committed)
        row["bitmap"] = base64(bits);
    return row;
}
void Archive::checkpoint() {
    if (!file_ || !file_->dirty || file_->fd.fd() < 0)
        return;
    file_->fd.sync();
    store_.db.put(Files, file_->path + "/" + file_->name, file_->record());
    file_->dirty = 0;
}
Ack Archive::publish() {
    auto &f = *file_;
    f.committed = true;
    f.dirty = 0;
    f.bits.clear();
    try {
        store_.db.put(Files, f.path + "/" + f.name, f.record());
    } catch (...) {
        file_.reset();
        throw;
    }
    return f.progress();
}

// Map recorder-wide frame positions back into a numbered SD segment. A block
// may straddle several frames or a gap. Advertise it only if every byte exists.
void Archive::seedLive(Transfer &f, uint16_t index, const Directory &dir) {
    if (!index || index == Marks || f.total % LiveFrameBytes || !dir.exists("live.opus.part") ||
        store_.db.get(LiveSessions, f.path).is_null())
        return;
    auto spool = dir.open("live.opus.part");
    const auto end = spool.size();
    size_t start = 0;
    for (uint16_t i = 1; i < index; ++i) {
        auto prev = store_.db.get(Files, f.path + "/" + filename(i));
        if (prev.is_null() || !prev.at("committed").get<bool>())
            return;
        const auto n = prev.at("bytes").get<size_t>();
        if (n % LiveFrameBytes)
            return;
        start += n;
        if (start >= end)
            return;
    }
    const auto length = std::min<size_t>(end - start, f.total) / LiveFrameBytes * LiveFrameBytes;
    size_t run = 0;
    auto covered = [&](size_t until) {
        const auto last = until == f.total ? f.count() : until / f.block;
        for (size_t block = (run + f.block - 1) / f.block; block < last; ++block) {
            f.bits[block / 8] |= char(1U << (block % 8));
            // Count the entire bitmap, including islands beyond the first
            // 32-bit ACK and a possibly short final block.
            f.liveBytes += std::min<size_t>(f.block, f.total - block * f.block);
        }
    };
    for (size_t pos = 0; pos < length;) {
        auto data = spool.read(std::min(length - pos, 1024 * LiveFrameBytes), start + pos);
        f.fd.write(data, pos);
        for (size_t i = 0; i < data.size(); i += LiveFrameBytes) {
            if (!liveFrame(Bytes(data).substr(i, LiveFrameBytes))) {
                covered(pos + i);
                run = pos + i + LiveFrameBytes;
            }
        }
        pos += data.size();
    }
    covered(length);
    f.advance();
    // A different file with the same session name must get a clean transfer.
    if (f.first == f.count() && !f.fd.matches(f.total, f.digest)) {
        f.first = 0;
        f.liveBytes = 0;
        std::fill(f.bits.begin(), f.bits.end(), 0);
    }
}

Ack Archive::begin(const Message &m) {
    const auto block = read16(m.body.substr(32));
    if (block < 256 || block > MaxPayload)
        return {Invalid};
    const auto digest = hex(m.body.substr(0, 32)), path = base_ + m.sid, name = filename(m.index);
    const auto key = path + "/" + name;
    if (file_) {
        auto &f = *file_;
        if (f.path == path && f.name == name && f.total == m.total && f.digest == digest &&
            (f.committed || (f.fd.fd() >= 0 && f.block == block)))
            return f.progress();
        checkpoint();
        file_.reset();
    }
    auto next = std::make_unique<Transfer>();
    auto &f = *next;
    f.path = path;
    f.name = name;
    f.digest = digest;
    f.total = m.total;
    f.block = block;
    const auto saved = store_.db.get(Files, key);
    const bool fresh = saved.is_null();
    if (fresh && !store_.db.get(Sessions, path).is_null())
        return {Conflict};
    if (!fresh && (saved.at("bytes") != m.total || saved.at("sha256") != digest))
        return {Conflict};
    Directory dir(store_.config.root, path, true);
    const bool stored = !fresh && saved.at("committed") == true;
    if (stored || dir.exists(name)) {
        // The file may have been renamed just before a crash. Only a match
        // with the original persisted manifest is eligible for recovery.
        if (fresh || !dir.open(name).matches(f.total, f.digest))
            return {stored ? StorageError : Conflict};
        f.block = saved.at("block");
        f.liveBytes = saved.value("live_bytes", 0U);
        file_ = std::move(next);
        if (stored) {
            file_->committed = true;
            return file_->progress();
        }
        dir.sync();
        return publish();
    }
    f.fd = dir.open(name + ".part", true);
    if (fresh || saved.at("block") != block || f.fd.size() != f.total) {
        f.bits.resize((f.count() + 7) / 8, 0);
        f.fd.resize(f.total);
        // Only seed a fresh manifest. A bad hash clears the saved bitmap and
        // must never cause the same suspect bytes to be acknowledged again.
        if (fresh)
            seedLive(f, m.index, dir);
        f.fd.sync();
        dir.sync();
        store_.db.put(Files, key, f.record());
    } else {
        f.bits = unbase64(saved.at("bitmap").get<std::string>());
        f.liveBytes = saved.value("live_bytes", 0U);
        if (f.bits.size() != (f.count() + 7) / 8)
            return {StorageError};
    }
    f.advance();
    file_ = std::move(next);
    return file_->progress();
}

Ack Archive::commit() {
    auto &f = *file_;
    if (f.first < f.count())
        return f.progress();
    f.fd.sync();
    if (!f.fd.matches(f.total, f.digest)) {
        std::fill(f.bits.begin(), f.bits.end(), 0);
        f.first = 0;
        f.liveBytes = 0;
        f.dirty = 1;
        checkpoint();
        return {BadHash};
    }
    auto dir = Directory(store_.config.root, f.path, false);
    try {
        f.fd.close();
        dir.publish(f.name + ".part", f.name);
    } catch (...) {
        file_.reset();
        throw;
    }
    return publish();
}

Ack Archive::process(const Message &m) {
    const auto ack = transfer(m);
    if (file_ && m.op != Finish && m.index != Marks &&
        (ack.status == Partial || ack.status == Stored || ack.status == BadHash)) {
        try {
            preview(m, ack.status);
        } catch (const std::exception &) {
            // Playback must never interfere with the authoritative upload.
        }
    }
    return ack;
}

void Archive::preview(const Message &m, Status status) {
    auto &f = *file_;
    if (status == BadHash) {
        f.previewEnd = 0;
        preview_ = store_.previews.begin(store_.db, f.path, true);
        return;
    }
    if (!preview_ && m.op == Begin) {
        if (m.index && store_.db.get(Files, f.path + "/" + filename(0)).is_null())
            return;
        preview_ = store_.previews.begin(store_.db, f.path, false);
    }
    if (!preview_ || !m.index)
        return;
    const auto end = f.committed || f.first == f.count() ? f.total : f.first * f.block;
    // Even a maximum-size packet may straddle several small blocks. Submit
    // those immediately, then batch until a window ends or 16 KiB arrive.
    if (end && (end != f.previewEnd || m.op == Commit) &&
        (m.op != Data || f.previewEnd < 1277 || end >= f.previewEnd + 16384 || end == f.total)) {
        store_.previews.extend(preview_, m.index, end);
        f.previewEnd = end;
    }
}

Ack Archive::transfer(const Message &m) {
    if (m.op == Begin) {
        if (lastBegin_ && int32_t(m.request - *lastBegin_) < 0)
            return {Invalid};
        lastBegin_ = m.request;
        if (m.sid != sid_) {
            sid_ = m.sid;
            preview_.reset();
            persistUs_ = 0;
        }
        return begin(m);
    }
    if (m.op == Finish)
        return finish(m);
    if (!file_ || file_->path != base_ + m.sid || file_->name != filename(m.index) ||
        file_->total != m.total)
        return {Invalid};
    auto &f = *file_;
    if (f.committed)
        return f.progress();
    if (m.op == Poll) {
        if (f.dirty >= 64)
            checkpoint();
        return f.progress();
    }
    if (m.op == Commit) {
        auto start = Clock::now();
        auto ack = commit();
        persistUs_ += elapsed(start);
        return ack;
    }
    if (m.op != Data || m.offset >= f.total || m.offset % f.block ||
        m.body.size() != std::min(f.block, f.total - m.offset))
        return {Invalid};
    auto n = m.offset / f.block;
    if (n > f.first + 31)
        return {Invalid};
    if (!f.has(n)) {
        f.fd.write(m.body, m.offset);
        f.bits[n / 8] |= char(1U << (n % 8));
        f.advance();
        ++f.dirty;
    }
    return {};
}

Ack Archive::finish(const Message &m) {
    const auto start = Clock::now();
    const auto count = read16(m.body);
    if (!count || count > MaxAudio || uint8_t(m.body[2]) > 1)
        return {Invalid};
    const bool marks = m.body[2] == 1;
    const auto session = base_ + m.sid;
    const auto prefix = session + "/";
    auto prev = store_.db.get(Sessions, session);
    if (!prev.is_null() && (prev.at("files") != count || prev.at("marks") != marks))
        return {Conflict};

    // Undeclared parts, including an unfinished part, prevent publication.
    bool extra = false;
    if (count < MaxAudio)
        store_.db.scan(
            Files, prefix + filename(count + 1), prefix + ":",
            [&](Bytes, const Json &) { extra = true; }, 1);
    if (extra || (!marks && !store_.db.get(Files, prefix + filename(Marks)).is_null()))
        return {Conflict};

    std::vector<Json> manifest;
    uint64_t audioBytes = 0;
    for (int i = 0; i <= count + int(marks); ++i) {
        auto row = store_.db.get(Files, prefix + filename(i > count ? Marks : i));
        if (row.is_null() || row.at("committed") != true)
            return {Invalid};
        if (i && i <= count)
            audioBytes += row.at("bytes").get<uint64_t>();
        manifest.push_back(std::move(row));
    }
    Directory dir(store_.config.root, session, false);
    for (size_t i = 0; i < manifest.size(); ++i) {
        const auto &rec = manifest[i];
        const auto n = rec.at("bytes").get<size_t>();
        auto file = dir.open(filename(i > count ? Marks : i));
        auto digest = rec.at("sha256").get<std::string>();
        if (i > 0 && i <= count) {
            if (!file.matches(n, digest))
                return {StorageError};
            continue;
        }
        if (!n || n > (i ? 1U << 20 : 4096U) || file.size() != n)
            return {StorageError};
        auto data = file.read(n);
        if (sha256(data) != digest)
            return {StorageError};
        if (i == 0) {
            try {
                auto j = parseJson(data);
                if (j.at("id") != m.sid || !j.at("files").is_number_unsigned() ||
                    j.at("files") != count || !j.at("size").is_number_unsigned() ||
                    j.at("size") != audioBytes || j.at("recording") != false)
                    return {Conflict};
            } catch (const std::exception &) {
                return {Conflict};
            }
        } else if (n < 6 || !data.starts_with("BMRK") ||
                   n != 6U + 4U * (uint8_t(data[4]) + (uint8_t(data[5]) << 8)))
            return {Conflict};
    }
    if (auto a = receiver_.admission(); a != Partial)
        return {a};
    if (prev.is_null()) {
        Json receipt{{"session", m.sid},           {"files", count},
                     {"audio_bytes", audioBytes},  {"marks", marks},
                     {"committed_at", unixTime()}, {"persist_us", persistUs_ + elapsed(start)}};
        store_.db.put(Sessions, session, receipt);
        try {
            LiveRecording::finish(store_, session);
        } catch (const std::exception &) {
            // The durable receipt takes precedence over cache cleanup.
        }
        // Conversion is a cache operation and can be retried on playback.
        try {
            store_.playback.prepare(store_.db, session);
        } catch (const std::exception &) {
        }
    }
    return {Stored};
}
} // namespace clip
