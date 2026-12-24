/* SPDX-License-Identifier: Apache-2.0 */
#include <errno.h>
#include <speex/speex_preprocess.h>
#include "audio_denoise.h"

/* Two consecutive 10 ms windows share the same filter state. This keeps the
 * DSP below 19 KiB while Opus and the Wi-Fi station share the system heap.
 * Neither the 20 ms encoder frame nor its transport affects this choice. */
enum { DENOISE_SAMPLES = AUDIO_SAMPLE_RATE / 100 };
_Static_assert(AUDIO_SAMPLE_RATE % 100 == 0 &&
               AUDIO_OPUS_FRAME_SIZE % DENOISE_SAMPLES == 0,
               "Opus frames must contain whole 10 ms DSP windows");
static SpeexPreprocessState *state;

void audio_denoise_stop(void)
{
    if (state) {
        speex_preprocess_state_destroy(state);
        state = NULL;
    }
}

int audio_denoise_start(bool enhanced, uint8_t noise_db, bool dereverb)
{
    audio_denoise_stop();
    if (!enhanced || !noise_db) {
        return 0;
    }
    state = speex_preprocess_state_init(DENOISE_SAMPLES, AUDIO_SAMPLE_RATE);
    if (!state) {
        return -ENOMEM;
    }
    int enabled = 1;
    int suppression = -(int)noise_db;
    /* The late-field estimate uses 1/16 of the smoothed speech power and
     * retains 3/4 of its previous value per 10 ms window. */
    int reverb = dereverb;
    float level = 0.0625f, decay = 0.75f;
    if (speex_preprocess_ctl(state, SPEEX_PREPROCESS_SET_DENOISE, &enabled) ||
        speex_preprocess_ctl(state, SPEEX_PREPROCESS_SET_NOISE_SUPPRESS, &suppression) ||
        speex_preprocess_ctl(state, SPEEX_PREPROCESS_SET_DEREVERB_LEVEL, &level) ||
        speex_preprocess_ctl(state, SPEEX_PREPROCESS_SET_DEREVERB_DECAY, &decay) ||
        speex_preprocess_ctl(state, SPEEX_PREPROCESS_SET_DEREVERB, &reverb)) {
        audio_denoise_stop();
        return -EINVAL;
    }
    return 1;
}

void audio_denoise_frame(int16_t pcm[AUDIO_OPUS_FRAME_SIZE])
{
    if (state) {
        for (size_t i = 0; i < AUDIO_OPUS_FRAME_SIZE; i += DENOISE_SAMPLES) {
            speex_preprocess_run(state, pcm + i);
        }
    }
}
