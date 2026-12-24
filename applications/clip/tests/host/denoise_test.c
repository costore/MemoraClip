/* SPDX-License-Identifier: Apache-2.0 */
#include <assert.h>
#include <math.h>
#include <stdint.h>
#include <stdio.h>
#include <stdlib.h>
#include <string.h>
#include "audio_denoise.h"

/* Inject a single failure at every allocation in the actual DSP library. */
static size_t allocations, fail_at, used, peak;
union allocation {
    max_align_t align;
    size_t bytes;
};

void *k_malloc(size_t size)
{
    if (++allocations == fail_at) {
        return NULL;
    }
    union allocation *p = malloc(sizeof(*p) + size);
    assert(p);
    p->bytes = size;
    used += size;
    if (used > peak) {
        peak = used;
    }
    return p + 1;
}

void k_free(void *ptr)
{
    if (!ptr) {
        return;
    }
    union allocation *p = (union allocation *)ptr - 1;
    assert(used >= p->bytes);
    used -= p->bytes;
    free(p);
}

static void check_bypass(void)
{
    int16_t pcm[AUDIO_OPUS_FRAME_SIZE] = {1, -6, 34};
    int16_t original[AUDIO_OPUS_FRAME_SIZE];
    memcpy(original, pcm, sizeof(pcm));
    audio_denoise_frame(pcm);
    assert(!memcmp(pcm, original, sizeof(pcm)));
    assert(!used);
}

static void check_allocations(void)
{
    assert(audio_denoise_start(true, 12, true) == 1);
    size_t count = allocations;
    assert(count > 0 && peak < 19 * 1024);
    audio_denoise_stop();
    check_bypass();
    for (fail_at = 1; fail_at <= count; fail_at++) {
        allocations = 0;
        assert(audio_denoise_start(true, 12, true) < 0);
        check_bypass();
        audio_denoise_stop();
        assert(audio_denoise_start(true, 12, true) == 1);
        audio_denoise_stop();
        assert(!used);
    }
    fail_at = 0;
    printf("PASS all %zu DSP allocation failures, peak %zu bytes\n", count, peak);
}

/* Repeating the same input after a mode switch must give the same samples.
 * Check both 10 ms halves, including steady noise after the filter adapts. */
enum { FRAMES = 300 };
static int16_t expected[FRAMES][AUDIO_OPUS_FRAME_SIZE];

static void check_session(bool first)
{
    uint32_t seed = 7;
    uint64_t input[2] = {0}, output[2] = {0};
    allocations = 0;
    assert(audio_denoise_start(false, 12, true) == 0);
    check_bypass();
    assert(audio_denoise_start(true, 0, false) == 0);
    check_bypass();
    assert(!allocations);
    assert(audio_denoise_start(true, 12, true) == 1);
    size_t init_count = allocations;
    for (int f = 0; f < FRAMES; ++f) {
        int16_t pcm[AUDIO_OPUS_FRAME_SIZE];
        for (size_t i = 0; i < AUDIO_OPUS_FRAME_SIZE; ++i) {
            seed = seed * 1664525U + 1013904223U;
            pcm[i] = (int)(seed >> 21) - 1024;
            if (f >= 100) {
                input[i / (AUDIO_OPUS_FRAME_SIZE / 2)] += pcm[i] * pcm[i];
            }
        }
        audio_denoise_frame(pcm);
        if (first) {
            memcpy(expected[f], pcm, sizeof(pcm));
        } else {
            assert(!memcmp(expected[f], pcm, sizeof(pcm)));
        }
        if (f >= 100) {
            for (size_t i = 0; i < AUDIO_OPUS_FRAME_SIZE; ++i) {
                output[i / (AUDIO_OPUS_FRAME_SIZE / 2)] += pcm[i] * pcm[i];
            }
        }
    }
    for (int half = 0; half < 2; ++half) {
        assert(output[half] > 0 && output[half] < input[half] / 2);
    }
    assert(allocations == init_count);
    assert(audio_denoise_start(false, 12, true) == 0);
    check_bypass();
    audio_denoise_stop();
}

struct tone_energy {
    double direct;
    double tail;
};

/* A repeatable direct sound and a decaying reflection after it. The same
 * denoiser runs for both trials. Ignore the first few adaptation cycles. */
static struct tone_energy reflection(bool dereverb)
{
    struct tone_energy energy = {0};
    assert(audio_denoise_start(true, 12, dereverb) == 1);
    for (int f = 0; f < 400; ++f) {
        int16_t pcm[AUDIO_OPUS_FRAME_SIZE];
        for (int i = 0; i < AUDIO_OPUS_FRAME_SIZE; ++i) {
            double t = (f % 50 + (double)i / AUDIO_OPUS_FRAME_SIZE) / 50;
            double envelope = t < 0.25 ? 1 : 0.4 * exp(-log(1000) * (t - 0.25) / 0.6);
            double x = sin(2 * M_PI * 370 * t) + 0.65 * sin(2 * M_PI * 750 * t) +
                       0.25 * sin(2 * M_PI * 1830 * t);
            pcm[i] = f < 100 ? 0 : lround(5400 * envelope * x);
        }
        audio_denoise_frame(pcm);
        if (f >= 150) {
            for (int i = 0; i < AUDIO_OPUS_FRAME_SIZE; ++i) {
                if (f % 50 >= 3 && f % 50 < 11) {
                    energy.direct += (double)pcm[i] * pcm[i];
                } else if (f % 50 >= 16 && f % 50 < 21) {
                    energy.tail += (double)pcm[i] * pcm[i];
                }
            }
        }
    }
    audio_denoise_stop();
    return energy;
}

static void check_reflection(void)
{
    struct tone_energy off = reflection(false);
    struct tone_energy on = reflection(true);
    assert(off.direct > 0 && off.tail > 0);
    assert(on.direct > 0.9 * off.direct);
    assert(on.tail > 0 && on.tail / on.direct < 0.85 * off.tail / off.direct);
    printf("PASS reflected tail %.2f dB, direct tone %.2f dB\n",
           10 * log10(on.tail / off.tail), 10 * log10(on.direct / off.direct));
}

void check_pcm(void);

int main(void)
{
    check_allocations();
    check_session(true);
    check_session(false);
    puts("PASS enhanced noise suppression, normal bypass, no per-frame allocation, fresh state");
    check_reflection();
    check_pcm();
    assert(!used);
    return 0;
}
