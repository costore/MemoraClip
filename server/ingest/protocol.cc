// SPDX-License-Identifier: Apache-2.0
#include "ingest/protocol.h"
#include "ingest/archive.h"

#include <algorithm>
#include <cstring>

namespace clip {
uint16_t read16(Bytes b) { return (uint16_t(uint8_t(b[0])) << 8) | uint8_t(b[1]); }
uint32_t read32(Bytes b) { return uint32_t(read16(b)) << 16 | read16(b.substr(2)); }
void put32(char *dst, uint32_t n) {
    for (int shift = 24; shift >= 0; shift -= 8)
        *dst++ = static_cast<char>(n >> shift);
}

namespace {
bool validLive(const Message &m) {
    if (m.op == LiveOpen || m.op == LiveClose) {
        if (m.index || m.offset || m.total)
            return false;
        return m.op == LiveClose ? m.body.empty()
                                 : m.body == Bytes("\x01\x01\x3e\x80\x14\x32\x0d\x00", 8);
    }
    if (m.total == 0 || m.index < 1 || m.index > 50 || m.total > MaxLiveFrames - m.index + 1)
        return false;
    if (m.op == LivePoll)
        return !m.offset && m.body.empty();
    if (m.op != LiveData || m.offset >= m.index || m.offset % 13 ||
        m.body.size() != 82 * std::min<uint32_t>(m.index - m.offset, 13))
        return false;
    for (size_t n = 0; n < m.body.size(); n += 82) {
        if (!liveFrame(m.body.substr(n, LiveFrameBytes)))
            return false;
    }
    return true;
}
} // namespace

std::optional<Message> Message::parse(Bytes b) {
    if (b.size() < 32 || b.size() > 32 + MaxPayload || b[0] != 1 ||
        read16(b.substr(30)) != b.size() - 32)
        return {};
    Message m{uint8_t(b[1]),        read32(b.substr(2)),  std::string(b.substr(6, 14)),
              read16(b.substr(20)), read32(b.substr(22)), read32(b.substr(26)),
              b.substr(32)};
    if (!sessionId(m.sid) || (m.sid == "00000000000000") != (m.op == Hello) ||
        (m.index > MaxAudio && m.index != Marks))
        return {};
    if (m.op == Hello || m.op == Finish) {
        if (m.index || m.offset || m.total || m.body.size() != (m.op == Hello ? 24U : 3U))
            return {};
    } else if (m.op >= LiveOpen && m.op <= LiveClose) {
        if (!validLive(m))
            return {};
    } else {
        if (!m.total || m.total > (64U << 20) || (m.index == 0 && m.total > 4096) ||
            (m.index == Marks && m.total > (1U << 20)) || m.offset > m.total ||
            (m.op != Data && m.offset))
            return {};
        switch (m.op) {
        case Begin:
            if (m.body.size() != 34)
                return {};
            break;
        case Data:
            if (m.body.empty() || m.body.size() > m.total - m.offset)
                return {};
            break;
        case Poll:
        case Commit:
            if (!m.body.empty())
                return {};
            break;
        default:
            return {};
        }
    }
    return m;
}

bool Burst::complete() const { return count && bits == (1U << ((count + 12) / 13)) - 1; }
Json Live::status() const {
    auto age = unixMillis() - lastAt;
    Json reply{{"v", 1},
               {"streaming", !ended && received && age >= 0 && age <= 3500},
               {"received_frames", received},
               {"missing_frames", missing},
               {"packets", packets},
               {"duplicates", duplicates},
               {"complete_batches", completed},
               {"last_frame", lastFrame}};
    if (!sid.empty())
        reply["session"] = sid;
    if (!digest.empty())
        reply["last_batch_sha256"] = digest;
    if (lastAt)
        reply["received_at_ms"] = lastAt;
    return reply;
}

Live::~Live() {
    if (recording && !ended) {
        try {
            recording->publish(ring[pos], true, true);
        } catch (const std::exception &) {
            // A dropped association cannot grant a file or session receipt.
        }
    }
}

Ack Live::process(const Message &m) {
    if (!validLive(m))
        return {Invalid};
    if (m.op == LiveOpen) {
        if (ended || (!sid.empty() && m.sid != sid))
            return {Conflict};
        sid = m.sid;
        return {};
    }
    if (sid.empty() || sid != m.sid)
        return {Invalid};
    if (m.op == LiveClose) {
        recording->publish(ring[pos], true, true);
        ended = true;
        return {};
    }
    if (ended)
        return {Invalid};
    const auto &current = ring[pos];
    if (current.first != m.total) {
        if (current.first) {
            if (m.total < current.first + current.count)
                return {Invalid};
            if (!current.complete())
                recording->publish(current, true);
            pos = (pos + 1) % ring.size();
        }
        ring[pos] = Burst{m.total, m.index};
        lastFrame = m.total + m.index - 1;
        missing = lastFrame - received;
    } else if (current.count != m.index)
        return {Conflict};
    auto &b = ring[pos];
    if (m.op == LivePoll) {
        recording->publish(b, false);
        return {Partial, 0, b.bits};
    }
    const uint32_t bit = 1U << (m.offset / 13);
    auto *dst = b.data.data() + 82 * m.offset;
    if (b.bits & bit) {
        if (std::memcmp(dst, m.body.data(), m.body.size()))
            return {Conflict};
        ++duplicates;
        return {};
    }
    recording->save(b.first + m.offset, m.body);
    std::memcpy(dst, m.body.data(), m.body.size());
    b.bits |= bit;
    b.received = lastAt = unixMillis();
    ++packets;
    received += m.body.size() / 82;
    missing = lastFrame - received;
    if (b.complete()) {
        recording->publish(b, false);
        ++completed;
        digest = sha256(Bytes(b.data.data(), b.count * 82));
    }
    return {};
}

Receiver::Receiver(Store &s, std::string handle) : store_(s), handle_(std::move(handle)) {}
Receiver::~Receiver() { store_.detach(handle_, this); }
void Receiver::invalidate() {
    revoked_ = true;
    archive_.reset();
    live_.reset();
}
void Receiver::allowLive(bool allow) {
    grant_["AllowLive"] = allow;
    if (!allow)
        live_.reset();
}
Json Receiver::liveStatus() const { return live_ ? live_->status() : Live{}.status(); }
Status Receiver::admission() const {
    if (revoked_ || grant_.is_null())
        return Revoked;
    const auto now = unixTime();
    return now < grant_.at("issued").get<int64_t>() || now >= grant_.at("expires").get<int64_t>()
               ? Expired
               : Partial;
}
Ack Receiver::process(const Message &m) {
    try {
        if (m.op == Hello && !revoked_) {
            if (m.body.size() != 24)
                return {Invalid};
            const auto device = hex(m.body.substr(0, 8)), scope = hex(m.body.substr(8));
            if (grant_.is_null())
                grant_ = store_.activate(handle_, device, scope, this);
            else if (grant_.at("device") != device || grant_.at("scope_id") != scope)
                return {Revoked};
        }
        auto status = admission();
        if (status != Partial)
            return {status};
        if (m.op == Hello)
            return {Partial, 0, static_cast<uint32_t>(unixTime())};
        if (m.op >= LiveOpen && m.op <= LiveClose) {
            if (!grant_.value("AllowLive", true))
                return {Revoked};
            if (archive_ || (!live_ && m.op != LiveOpen))
                return {Invalid};
            if (!live_) {
                require(sessionId(m.sid) && m.sid != "00000000000000" && validLive(m));
                const auto path = basePath(grant_) + m.sid;
                if (!store_.db.get(Sessions, path).is_null())
                    return {Conflict};
                auto next = std::make_unique<Live>();
                next->recording = std::make_unique<LiveRecording>(store_, path);
                live_ = std::move(next);
            }
            return live_->process(m);
        }
        if (live_)
            return {Invalid};
        if (!archive_)
            archive_ = std::make_unique<Archive>(store_, grant_, *this);
        return archive_->process(m);
    } catch (const RequestError &) {
        return {m.op == Hello ? Revoked : Invalid};
    } catch (const std::exception &) {
        return {StorageError};
    }
}
std::optional<std::string> Receiver::receive(Bytes packet) {
    auto m = Message::parse(packet);
    if (!m)
        return {};
    const auto ack = process(*m);
    if ((m->op == Data || m->op == LiveData) && ack.status == Partial)
        return {};
    std::string reply(packet.substr(0, 32));
    reply.resize(37);
    reply[1] |= 0x80;
    put32(reply.data() + 22, ack.offset);
    reply[30] = 0;
    reply[31] = 5;
    reply[32] = ack.status;
    put32(reply.data() + 33, ack.mask);
    return reply;
}
} // namespace clip
