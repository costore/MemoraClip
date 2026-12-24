// SPDX-License-Identifier: Apache-2.0
#pragma once
#include "ingest/protocol.h"
#include "storage/files.h"

namespace clip {
class Archive {
  public:
    Archive(Store &store, const Json &grant, const Receiver &receiver);
    ~Archive();
    Ack process(const Message &m);

  private:
    struct Transfer {
        std::string path, name, digest, bits;
        File fd;
        uint32_t total = 0, block = 0, first = 0, dirty = 0, previewEnd = 0;
        uint32_t liveBytes = 0;
        bool committed = false;
        uint32_t count() const;
        bool has(uint32_t n) const;
        void advance();
        Ack progress() const;
        Json record() const;
    };
    Store &store_;
    const Receiver &receiver_;
    const std::string base_;
    std::unique_ptr<Transfer> file_;
    std::shared_ptr<UploadDecoder> preview_;
    std::string sid_;
    int64_t persistUs_ = 0;
    std::optional<uint32_t> lastBegin_;
    void seedLive(Transfer &file, uint16_t index, const Directory &dir);
    Ack transfer(const Message &m);
    void preview(const Message &m, Status status);
    Ack begin(const Message &m);
    Ack commit();
    Ack finish(const Message &m);
    void checkpoint();
    Ack publish();
};
} // namespace clip
