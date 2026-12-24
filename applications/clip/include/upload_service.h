/* SPDX-License-Identifier: Apache-2.0 */
#ifndef CLIP_UPLOAD_SERVICE_H
#define CLIP_UPLOAD_SERVICE_H
#include "upload_config.h"
#include <zephyr/kernel.h>

/* Index and reason values persist in LittleFS. Only append new reasons. */
enum upload_reason {
	REASON_NONE, NO_PROFILE, BAD_PASSWORD, AP_MISSING, DHCP_FAILED,
	NETWORK_FAILED, SERVER_UNREACHABLE, SERVER_IDENTITY, AUTH_REQUIRED,
	AUTH_EXPIRED, AUTH_DENIED, STORAGE_FAILURE, FILE_CHANGED, PAUSED,
	LOW_BATTERY, RECEIPT_FAILED, LINK_LOST, NO_MEMORY, BUSY, QUEUE_FULL, LIVE_DENIED,
	/* A local receipt is durable. Only SD reclamation is outstanding. */
	CLEANUP_PENDING, CLEANUP_MARKS
};
enum upload_action { AUTO_PENDING, MANUAL_ALL, MANUAL_ONE, CHECK_SERVER, JOIN_ONLY, LIVE_AUDIO, CHECK_LINK };
struct upload_live {
	char sid[15];
	uint32_t started_ms, first_ms, confirmed, packets, repairs, ack_ms, last_ms;
	uint32_t captured;
	bool recording, streaming;
	enum upload_reason reason;
};
/* Read under upload_lock. No audio or connection credentials. */
void upload_live_snapshot(struct upload_live *result);
struct upload_job {
	char sid[15];
	uint8_t version;
	uint32_t bytes;
	uint16_t files;
	uint8_t persisted, automatic, error;
	uint8_t tag[16];
};

static inline bool upload_needs_cleanup(const struct upload_job *job)
{
	return job->persisted &&
	       (job->error == CLEANUP_PENDING || job->error == CLEANUP_MARKS);
}

struct upload_state {
	uint16_t count, queued, current, cleaning;
	uint32_t done, total, bps;
	uint32_t join_ms, handshake_ms, first_ms, last_ms, elapsed_ms, stable_ms;
	uint32_t rtt_us, sent, retransmits, new_bytes, read_ms, hash_ms, send_ms;
	uint32_t wait_ms, resumed, backpressure, timeouts, sd_kib_s;
	uint16_t band_mhz;
	uint8_t channel;
	int8_t rssi;
	size_t crypto_high, stack_free;
	enum upload_reason reason;
	const char *phase;
	uint32_t relay_epoch;
	bool verified, authorized, persisted, joined, relaying;
	int profile;
	uint8_t failures[UPLOAD_NETWORKS];
	char session[15];
};

/* Serializes queue metadata, state snapshots, provisioning and request admission.
 * Never hold this lock while waiting on the dispatcher, Wi-Fi or the network. */
extern struct k_mutex upload_lock;
extern struct upload_state upload_state;
int upload_control_register(void);
bool upload_owner_present(uint32_t link);
const char *upload_reason_string(enum upload_reason reason);
int upload_job_read(unsigned i, struct upload_job *job);
int upload_change_config(struct upload_config *cfg, bool replace);
int upload_change_route(struct upload_config *cfg);
int upload_request(enum upload_action action, unsigned index);
bool upload_is_busy(void);
bool upload_can_edit_wifi(void);
/* Called with upload_lock held. Yield may drop it while the radio shuts down. */
bool upload_wifi_probe(void);
void upload_yield_wifi(void);
void upload_profiles_changed(unsigned first);
int64_t upload_wifi_edit_until(void);
bool upload_expired(const struct upload_config *cfg);
void upload_ipv4(const struct upload_config *cfg, char ip[16]);
#endif
