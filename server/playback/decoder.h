// SPDX-License-Identifier: Apache-2.0
#pragma once
#include "common/common.h"

#include <memory>
#include <opus.h>

namespace clip {
// Keep the codec state across numbered files in one recording.
class RecordingDecoder {
  public:
    explicit RecordingDecoder(int channels);
    // Leave an incomplete packet untouched until the next upload block arrives.
    bool decode(Bytes &frames, std::string &pcm);

  private:
    int channels_;
    std::unique_ptr<OpusDecoder, decltype(&opus_decoder_destroy)> decoder_{nullptr,
                                                                           opus_decoder_destroy};
};
} // namespace clip
