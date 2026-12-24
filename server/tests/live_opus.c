/* SPDX-License-Identifier: Apache-2.0 */
/* Host fixture for the Clip live encoder. Only synthetic tones on stdout.
 * With --decode, validate length-prefixed Opus from a test server as it arrives. */
#include <opus.h>
#include <stdint.h>
#include <stdio.h>
#include <string.h>

int main(int argc, char **argv)
{
	int err = OPUS_OK;
	const int decode = argc == 2 && !strcmp(argv[1], "--decode");
	OpusDecoder *decoder = opus_decoder_create(16000, 1, &err);
	OpusEncoder *encoder = NULL;
	if (!decoder || err || (!decode && argc != 1)) {
		return 1;
	}
	if (!decode) {
		encoder = opus_encoder_create(16000, 1, OPUS_APPLICATION_RESTRICTED_CELT, &err);
		if (!encoder || err || opus_encoder_ctl(encoder, OPUS_SET_BITRATE(32000)) ||
		    opus_encoder_ctl(encoder, OPUS_SET_VBR(0)) ||
		    opus_encoder_ctl(encoder, OPUS_SET_COMPLEXITY(1)) ||
		    opus_encoder_ctl(encoder, OPUS_SET_SIGNAL(OPUS_SIGNAL_VOICE)) ||
		    opus_encoder_ctl(encoder, OPUS_SET_LSB_DEPTH(16)) ||
		    opus_encoder_ctl(encoder, OPUS_SET_INBAND_FEC(0)) ||
		    opus_encoder_ctl(encoder, OPUS_SET_DTX(0))) {
			return 2;
		}
		/* This version's create() calls init(NULL, ...) for the exact size. */
		fprintf(stderr, "Host encoder bytes: AUDIO %d CELT %d\n",
			opus_encoder_get_size(1),
			opus_encoder_init(NULL, 16000, 1, OPUS_APPLICATION_RESTRICTED_CELT));
	}
	uint16_t phase = 0;
	uint32_t frames = 0;
	for (; decode || frames < 3000; ++frames) {
		opus_int16 pcm[320], decoded[320];
		uint8_t buf[82] = {80, 0};
		if (decode) {
			size_t n = fread(buf, 1, sizeof(buf), stdin);
			if (!n && feof(stdin)) {
				break;
			}
			if (n != sizeof(buf) || buf[0] != 80 || buf[1]) {
				return 3;
			}
		} else {
			for (int j = 0; j < 320; ++j) {
				phase += 1273 + frames / 50 % 350;
				pcm[j] = (int)(phase < 32768 ? phase : 65535 - phase) - 16384;
			}
			if (opus_encode(encoder, pcm, 320, buf + 2, 80) != 80) {
				return 4;
			}
		}
		if (opus_decode(decoder, buf + 2, 80, decoded, 320, 0) != 320) {
			return 5;
		}
		if (!decode && fwrite(buf, 1, sizeof(buf), stdout) != sizeof(buf)) {
			return 6;
		}
		if (decode && (frames + 1) % 50 == 0) {
			printf("%u\n", frames + 1);
			fflush(stdout);
		}
	}
	if (encoder) {
		opus_encoder_destroy(encoder);
	}
	opus_decoder_destroy(decoder);
	return frames ? 0 : 7;
}
