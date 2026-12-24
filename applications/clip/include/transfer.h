/* SPDX-License-Identifier: Apache-2.0 */
#ifndef CLIP_TRANSFER_H
#define CLIP_TRANSFER_H
#include <stdbool.h>
#include <stddef.h>
#include <stdint.h>

int transfer_init(void);
void transfer_enqueue(const char *sid, uint32_t files, uint32_t size);
bool transfer_cancelled(void);
int transfer_stop_for_recording(void);
void transfer_kick(void);
void transfer_relay_available(void);
/* These are called only from the audio thread, never from the AT server. */
bool transfer_live_enabled(void);
void transfer_live_begin(const char *sid, bool resume);
void transfer_live_frame(const uint8_t *packet, size_t n);
void transfer_live_end(bool final);
int transfer_scan(char *result, size_t length);
int transfer_catalog(const char *before, char *result, size_t length);
bool transfer_catalog_cancelled(void);
/* Serialize recording startup and first DFU chunk with radio admission. */
bool transfer_claim_idle(void);
void transfer_release_idle(void);
int transfer_reset_config(void);
bool transfer_is_active(void);
int transfer_cancel(void);
bool transfer_window_active(void);
void transfer_preempt_for_recording(void);
void transfer_device_id(char *out, size_t len);
int transfer_get_current_session(char *session_id, size_t len, char *filename, size_t filename_len);
#endif
