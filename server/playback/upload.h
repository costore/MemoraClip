// SPDX-License-Identifier: Apache-2.0
#pragma once
#include "storage/database.h"

#include <condition_variable>
#include <deque>
#include <memory>
#include <mutex>
#include <thread>

namespace clip {
class UploadDecoder;

// A receiver owns the decoder for its current upload. Only the worker
// touches codec state. The network loop submits contiguous byte positions.
class UploadPreviews {
  public:
    explicit UploadPreviews(const std::string &root);
    ~UploadPreviews();
    std::shared_ptr<UploadDecoder> begin(Database &db, const std::string &path, bool reset);
    void extend(const std::shared_ptr<UploadDecoder> &decoder, uint16_t index, uint32_t end);

  private:
    struct Work {
        std::shared_ptr<UploadDecoder> decoder;
        uint16_t index;
        uint32_t end;
    };
    std::string root_;
    std::mutex mutex_;
    std::condition_variable wake_;
    std::deque<Work> queue_;
    std::jthread worker_;
    void run(std::stop_token stop);
};
} // namespace clip
