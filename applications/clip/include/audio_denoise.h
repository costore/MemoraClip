/* SPDX-License-Identifier: Apache-2.0 */
#ifndef CLIP_AUDIO_DENOISE_H
#define CLIP_AUDIO_DENOISE_H

#include <stdbool.h>
#include "audio.h"

/* Audio thread only. The recording mode is fixed for the whole session.
 * Returns 1 for active, 0 for bypass, or a negative error with bypass safe. */
int audio_denoise_start(bool enhanced, uint8_t noise_db, bool dereverb);
void audio_denoise_frame(int16_t pcm[AUDIO_OPUS_FRAME_SIZE]);
void audio_denoise_stop(void);

#endif
