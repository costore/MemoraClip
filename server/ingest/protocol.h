// SPDX-License-Identifier: Apache-2.0
#pragma once
#include "control/store.h"
#include "ingest/live.h"

#include <array>
#include <memory>
#include <optional>

namespace clip {
enum Operation : uint8_t {
    Hello = 1,
    Begin,
    Data,
    Poll,
    Commit,
    Finish,
    LiveOpen = 16,
    LiveData,
    LivePoll,
    LiveClose
};
enum Status : uint8_t {
    Partial = 0,
    Stored,
    Invalid,
    Expired,
    Revoked,
    BadHash,
    Conflict,
    StorageError
};
inline constexpr uint16_t Marks = 65535, MaxAudio = 9999, MaxPayload = 1120;
uint16_t read16(Bytes b);
uint32_t read32(Bytes b);
void put32(char *dst, uint32_t n);
struct Message {
    uint8_t op;
    uint32_t request;
    std::string sid;
    uint16_t index;
    uint32_t offset, total;
    Bytes body;
    static std::optional<Message> parse(Bytes packet);
};
struct Ack {
    Status status = Partial;
    uint32_t offset = 0, mask = 0;
};
struct Burst {
    uint32_t first = 0, count = 0, bits = 0;
    int64_t received = 0;
    std::array<char, 82 * 50> data{};
    bool complete() const;
};
struct Live {
    ~Live();
    std::unique_ptr<LiveRecording> recording;
    std::string sid, digest;
    bool ended = false;
    uint64_t received = 0, missing = 0, packets = 0, duplicates = 0, completed = 0;
    uint32_t lastFrame = 0;
    int64_t lastAt = 0;
    std::array<Burst, 8> ring{};
    size_t pos = 0;
    Json status() const;
    Ack process(const Message &m);
};
class Archive;
// A receiver is bound to one PSK identity and one authenticated association.
class Receiver {
  public:
    Receiver(Store &store, std::string handle);
    ~Receiver();
    Receiver(const Receiver &) = delete;
    Receiver &operator=(const Receiver &) = delete;
    std::optional<std::string> receive(Bytes packet);
    Ack process(const Message &m);
    void invalidate();
    void allowLive(bool allowed);
    Json liveStatus() const;
    Status admission() const;

  private:
    Store &store_;
    const std::string handle_;
    Json grant_;
    bool revoked_ = false;
    std::unique_ptr<Archive> archive_;
    std::unique_ptr<Live> live_;
};
} // namespace clip
