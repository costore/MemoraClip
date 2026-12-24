/* SPDX-License-Identifier: Apache-2.0 */
#include <assert.h>
#include <math.h>
#include <stdio.h>
#include <stdlib.h>
#include <string.h>
#include "audio_pcm.h"
#include "audio_denoise.h"

enum { N = AUDIO_OPUS_FRAME_SIZE };
static struct audio_pcm_state state;
static int16_t stereo[2 * N];

static void constant(int sample)
{
    for (size_t i = 0; i < 2 * N; ++i) {
        stereo[i] = sample;
    }
}

static void check_steps(void)
{
    for (int sign = -1; sign <= 1; sign += 2) {
        audio_pcm_reset(&state);
        constant(-sign * 29000);
        audio_pcm_process(&state, stereo);
        constant(sign * 29000);
        int16_t *mono = audio_pcm_process(&state, stereo);
        assert(sign * mono[0] > 0);
        for (int i = 0; i < 10; ++i) {
            mono = audio_pcm_process(&state, stereo);
        }
        assert(mono[N - 1] == 0);
    }
}

static void tone(int amplitude, int period)
{
    for (int i = 0; i < N; ++i) {
        stereo[2*i] = stereo[2*i + 1] = lround(amplitude * sin(2 * M_PI * i / period));
    }
}

static void check_transient(void)
{
    audio_pcm_reset(&state);
    tone(350, 64);
    int16_t *mono = NULL;
    for (int i = 0; i < 600; ++i) {
        mono = audio_pcm_process(&state, stereo);
    }
    assert(mono[16] > 1000);
    tone(28000, 16);
    mono = audio_pcm_process(&state, stereo);
    double fundamental = 0, quadrature = 0, energy = 0;
    for (int i = 0; i < N; ++i) {
        assert(abs(mono[i]) <= 25000);
        fundamental += mono[i] * sin(2 * M_PI * i / 16);
        quadrature += mono[i] * cos(2 * M_PI * i / 16);
        energy += (double)mono[i] * mono[i];
    }
    assert(energy > 0);
    assert(2 * (fundamental * fundamental + quadrature * quadrature) > 0.99 * N * energy);
}

static void check_alignment(void)
{
    int16_t reference[N];
    tone(28000, 8);
    audio_pcm_reset(&state);
    memcpy(reference, audio_pcm_process(&state, stereo), sizeof(reference));
    for (int lag = -1; lag <= 1; lag += 2) {
        for (int i = 0; i < N; ++i) {
            stereo[2*i + 1] = stereo[2*((i+lag+N)%N)];
        }
        audio_pcm_reset(&state);
        int16_t *mono = audio_pcm_process(&state, stereo);
        for (int i = N/2; i < N-1; ++i) {
            assert(abs(mono[i] - reference[i]) < 8);
        }
    }
}

static void check_extremes(void)
{
    for (int enhanced = 0; enhanced <= 1; ++enhanced) {
        audio_pcm_reset(&state);
        assert(audio_denoise_start(enhanced, 12, true) == enhanced);
        uint32_t seed = 53;
        for (int f = 0; f < 1000; ++f) {
            for (int i = 0; i < 2*N; ++i) {
                seed = seed * 1664525U + 1013904223U;
                stereo[i] = f < 500 ? (int)(seed >> 16) - 32768 :
                            (seed >> 31 ? INT16_MAX : INT16_MIN);
            }
            int16_t *mono = audio_pcm_process(&state, stereo);
            for (int i = 0; i < N; ++i) {
                assert(abs(mono[i]) <= 25000);
            }
        }
        audio_denoise_stop();
    }
}

void check_pcm(void)
{
    check_steps();
    check_transient();
    check_alignment();
    check_extremes();
    puts("PASS full-scale mic alignment, DC rejection, quiet-to-loud onset, peak headroom");
}
