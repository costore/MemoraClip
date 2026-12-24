/* SPDX-License-Identifier: Apache-2.0 */
#include <stdlib.h>
#include "audio_pcm.h"
#ifdef CONFIG_SPEEXDSP
#include "audio_denoise.h"
#endif

enum {
    FRAME = AUDIO_OPUS_FRAME_SIZE,
    UNITY = 1 << 12,
    MAX_GAIN = 16 * UNITY,
    PEAK_TARGET = 7500,
    PEAK_LIMIT = 24000,
};

void audio_pcm_reset(struct audio_pcm_state *state)
{
    state->dc_q10 = 0;
    state->envelope = 0;
    state->gain_q12 = UNITY;
}

/* The 28.5 mm mic spacing gives about 1.3 samples of maximum delay at 16 kHz.
 * Compare all three offsets across the frame. Absolute differences fit in
 * 32 bits even for opposite full-scale samples. Prefer zero delay on ties. */
static int mic_lag(const int16_t *stereo)
{
    int32_t prev = 0, same = 0, next = 0;

    for (int i = 1; i < FRAME - 1; ++i) {
        int left = stereo[2 * i];
        prev += abs(left - stereo[2 * i - 1]);
        same += abs(left - stereo[2 * i + 1]);
        next += abs(left - stereo[2 * i + 3]);
    }
    if (prev < same && prev < next) {
        return -1;
    }
    return (next < same && next < prev) ? 1 : 0;
}

#ifdef CONFIG_SPEEXDSP
static void high_pass(struct audio_pcm_state *state)
{
    /* ~100 Hz. Keep the fractional DC estimate so quiet inputs settle to
     * zero. A sudden full-scale reversal can exceed the int16_t range. */
    int32_t dc = state->dc_q10;
    for (int i = 0; i < FRAME; ++i) {
        int32_t diff = state->mono[i] - ((dc + 512) >> 10);
        dc += diff * 39;
        state->mono[i] = MIN(INT16_MAX, MAX(INT16_MIN, diff));
    }
    state->dc_q10 = dc;
}

static void level_frame(struct audio_pcm_state *state)
{
    int32_t peak = 0;
    for (int i = 0; i < FRAME; ++i) {
        int32_t magnitude = abs((int)state->mono[i]);
        peak = MAX(peak, magnitude);
    }

    /* Follow peaks immediately and decay over about 630 ms to avoid
     * raising the noise between syllables. */
    state->envelope = MAX(peak, state->envelope * 31 / 32);
    int32_t desired = UNITY;
    if (state->envelope > 200) {
        desired = PEAK_TARGET * UNITY / state->envelope;
        desired = MIN(MAX_GAIN, MAX(UNITY / 4, desired));
    }

    /* Use the peak of the frame already in hand as lookahead. Limit the
     * whole gain ramp before multiplying, preserving the waveform even when
     * a loud syllable follows a long, quiet passage. No extra frame delay. */
    int32_t limit = PEAK_LIMIT * UNITY / MAX(peak, 1);
    int32_t start = MIN(state->gain_q12, limit);
    int32_t delta = desired - start;
    /* Reduce gain quickly. Recover slowly, with a maximum 3.125% rise
     * per frame, so a pause does not pull up background noise. */
    int32_t step = delta < 0 ? -((-delta + 3) / 4) : MIN((delta + 383) / 384, start / 32);
    int32_t end = MIN(start + step, limit);
    for (int i = 0; i < FRAME; ++i) {
        int32_t gain = start + (end - start) * (i + 1) / FRAME;
        state->mono[i] = (state->mono[i] * gain + UNITY / 2) >> 12;
    }
    state->gain_q12 = end;
}
#endif

int16_t *audio_pcm_process(struct audio_pcm_state *state,
                           const int16_t stereo[AUDIO_OPUS_FRAME_SIZE * 2])
{
    int lag = mic_lag(stereo);
    for (int i = 0; i < FRAME; ++i) {
        int j = i + lag;
        int left = stereo[2 * i];
        /* At the edge there may be no matching right sample. Do not
         * duplicate a neighbour and introduce a transient every 20 ms. */
        state->mono[i] = (j < 0 || j >= FRAME) ? left : (left + stereo[2 * j + 1] + 1) >> 1;
    }
#ifdef CONFIG_SPEEXDSP
    high_pass(state);
    audio_denoise_frame(state->mono);
    level_frame(state);
#endif
    return state->mono;
}
