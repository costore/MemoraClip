// SPDX-License-Identifier: Apache-2.0
#include "playback/decoder.h"

#include <array>
#include <bit>

namespace clip {
namespace {
constexpr int Rate = 16000, MaxSamples = Rate * 120 / 1000;
}

RecordingDecoder::RecordingDecoder(int channels) : channels_(channels) {
    require(channels == 1 || channels == 2);
    int error;
    decoder_.reset(opus_decoder_create(Rate, channels, &error));
    require(decoder_ && error == OPUS_OK);
}

bool RecordingDecoder::decode(Bytes &frames, std::string &pcm) {
    if (frames.size() < 2)
        return false;
    const size_t n = uint8_t(frames[0]) + (size_t(uint8_t(frames[1])) << 8);
    require(n > 0 && n <= 1275);
    if (frames.size() < n + 2)
        return false;
    std::array<opus_int16, MaxSamples * 2> samples;
    const auto *data = reinterpret_cast<const unsigned char *>(frames.data() + 2);
    const int count = opus_decode(decoder_.get(), data, n, samples.data(), MaxSamples, 0);
    require(count > 0);
    frames.remove_prefix(n + 2);
    if constexpr (std::endian::native == std::endian::little)
        pcm.append(reinterpret_cast<const char *>(samples.data()), count * channels_ * 2);
    else
        for (int k = 0; k < count * channels_; ++k) {
            pcm += char(samples[k]);
            pcm += char(uint16_t(samples[k]) >> 8);
        }
    return true;
}
} // namespace clip
