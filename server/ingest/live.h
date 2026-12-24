// SPDX-License-Identifier: Apache-2.0
#pragma once
#include "storage/database.h"
#include "storage/files.h"

#include <memory>
#include <opus.h>

namespace clip {
struct Burst;
class Store;
inline constexpr size_t LiveFrameBytes = 82, LivePcmBytes = 640;
inline constexpr uint32_t MaxLiveFrames = (UINT32_MAX - 44) / LivePcmBytes;
bool liveFrame(Bytes frame);
Json selectPreview(const Json &live, const Json &upload);
Json previewEntry(const Json &row);

// One authenticated writer per recorder. The sparse Opus spool stays in recorder
// frame coordinates. The WAV is append-only so a reader can pin a stable prefix.
class LiveRecording {
  public:
    LiveRecording(Store &store, const std::string &path);
    void save(uint32_t first, Bytes packets);
    void publish(const Burst &burst, bool skipGaps, bool ended = false);
    static void finish(Store &store, const std::string &path);
    static void purge(Store &store, const std::string &prefix = {}, bool liveOnly = false);

  private:
    Database &db_;
    const std::string path_;
    Directory dir_;
    File spool_, wav_;
    std::unique_ptr<OpusDecoder, decltype(&opus_decoder_destroy)> decoder_{nullptr,
                                                                           opus_decoder_destroy};
    Json row_;
    uint32_t lastDecoded_ = 0;
};
} // namespace clip
