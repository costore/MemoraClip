/* SPDX-License-Identifier: Apache-2.0 */
/* Synthetic triangular tone only. No microphone or filesystem inputs.
 * Output is 12,800 raw 20 ms Opus frames prefixed with LE uint16 lengths,
 * matching storage_write_frame() in the Clip. Decode as a sanity check. */
#include <opus.h>
#include <stdint.h>
#include <stdio.h>

int main(void)
{
	int err = OPUS_OK;
	OpusEncoder *enc = opus_encoder_create(16000, 1, OPUS_APPLICATION_VOIP, &err);
	if (!enc || err || opus_encoder_ctl(enc, OPUS_SET_BITRATE(32000)) ||
	    opus_encoder_ctl(enc, OPUS_SET_VBR(0)) || opus_encoder_ctl(enc, OPUS_SET_DTX(0))) {
		return 1;
	}
	OpusDecoder *dec = opus_decoder_create(16000, 1, &err);
	if (!dec || err) {
		return 2;
	}
	uint16_t phase = 0;
	for (uint32_t i = 0; i < 12800; i++) {
		opus_int16 pcm[320], decoded[320];
		uint8_t frame[160];
		for (unsigned j = 0; j < 320; j++) {
			phase += 1273 + (i / 50) % 350;
			pcm[j] = (int)(phase < 32768 ? phase : 65535 - phase) - 16384;
		}
		int n = opus_encode(enc, pcm, 320, frame + 2, sizeof(frame) - 2);
		if (n != 80 || opus_decode(dec, frame + 2, n, decoded, 320, 0) != 320) {
			return 3;
		}
		frame[0] = n & 255;
		frame[1] = n >> 8;
		if (fwrite(frame, 1, n + 2, stdout) != (size_t)n + 2) {
			return 4;
		}
	}
	opus_decoder_destroy(dec);
	opus_encoder_destroy(enc);
	return fflush(stdout) == 0 ? 0 : 5;
}
