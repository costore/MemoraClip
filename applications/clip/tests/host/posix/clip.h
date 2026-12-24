/* SPDX-License-Identifier: Apache-2.0 */
#ifndef CLIP_H
#define CLIP_H
#include <stdbool.h>
enum clip_state { CLIP_STATE_IDLE, CLIP_STATE_WIFI_SYNC, CLIP_STATE_RECORDING };
bool clip_data_reset_pending(void);
#endif
