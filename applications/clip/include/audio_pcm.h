/* SPDX-License-Identifier: Apache-2.0 */
#ifndef CLIP_AUDIO_PCM_H
#define CLIP_AUDIO_PCM_H

#include "audio.h"

/* Owned by the recording thread. Reset once per recording, never on a
 * transport change or a new SD segment. */
struct audio_pcm_state {
    int32_t dc_q10;
    int32_t envelope;
    int32_t gain_q12;
    int16_t mono[AUDIO_OPUS_FRAME_SIZE];
};

void audio_pcm_reset(struct audio_pcm_state *state);
int16_t *audio_pcm_process(struct audio_pcm_state *state,
                           const int16_t stereo[AUDIO_OPUS_FRAME_SIZE * 2]);

#endif
