/* SPDX-License-Identifier: Apache-2.0 */
#ifndef CLIP_UPLOAD_CONFIG_H
#define CLIP_UPLOAD_CONFIG_H

#include <stddef.h>
#include <stdint.h>
#include <stdbool.h>

#define UPLOAD_NETWORKS 5
/* Bit 0 was a retired radio mode. It must never opt a user into streaming. */
#define UPLOAD_LIVE 2U
#define UPLOAD_LIVE_OFF 4U
#define GRANT_SIZE 88
#define RENEWAL_TAG_SIZE 32
/* The service ID is stable. Only the explicit IPv4 route dials it. */
#define GRANT_ROUTE 1
#define GRANT_ROUTE_IPV4 1
#define GRANT_ROUTE_DNS 2
#define UPLOAD_HOST_MAX 253
#define GRANT_SERVER 2
#define GRANT_PORT 6
#define GRANT_ISSUED 8
#define GRANT_EXPIRES 12
#define GRANT_DEVICE 16
#define GRANT_SCOPE 24
#define GRANT_HANDLE 40
#define GRANT_KEY 56

struct upload_profile {
	char ssid[33];
	/* The old 65th byte was always zero. Keep the on-disk profile size
	 * unchanged and never interpret a missing legacy PSK as consent. */
	char password[64];
	uint8_t open;
};

static inline bool upload_profile_joinable(const struct upload_profile *p)
{
	if (!p->ssid[0] || p->ssid[32] || p->password[63] || p->open > 1) {
		return false;
	}
	if (p->open) {
		return !p->password[0];
	}
	for (unsigned i = 0; i < 8; ++i) {
		if (!p->password[i]) {
			return false;
		}
	}
	return true;
}

/* Encoded grant fields are big-endian. No pointers or compiler padding on disk. */
struct upload_config {
	uint8_t version, count, automatic, flags;
	struct upload_profile profiles[UPLOAD_NETWORKS];
	uint8_t grant[GRANT_SIZE];
	char hostname[UPLOAD_HOST_MAX + 1];
};

/* An unconfigured recorder never transmits. Zero on a configured recorder
 * means the default. A user's explicit opt-out survives reboot and renewal. */
static inline bool upload_live_configured(const struct upload_config *cfg)
{
	return cfg->automatic && cfg->grant[0] && cfg->flags != UPLOAD_LIVE_OFF;
}

struct upload_stage {
	uint32_t link;
	int64_t until;
	char kind;
	uint16_t expected, received;
	uint8_t data[GRANT_SIZE + UPLOAD_HOST_MAX];
};

int upload_import_legacy(struct upload_config *cfg, const char *ssid, const char *psk);
int upload_profile_set(struct upload_config *cfg, const uint8_t *data, size_t len, unsigned *slot);
int upload_profile_move(struct upload_config *cfg, unsigned from, unsigned to);
int upload_profile_delete(struct upload_config *cfg, unsigned n);
int upload_config_validate(const struct upload_config *cfg, const uint8_t device[8]);
int upload_stage_feed(struct upload_stage *stage, uint32_t link, int64_t now, const char *args);
void upload_stage_clear(struct upload_stage *stage);

/* Internal LittleFS storage, never the SD or USB filesystem. */
int upload_config_init(const uint8_t device[8]);
int upload_config_read(struct upload_config *out);
int upload_config_write(const struct upload_config *cfg);
bool upload_hardware_protected(void);
int upload_atomic_write(const char *path, const void *src, size_t size);
int upload_exact_read(const char *path, void *out, size_t size);

#endif
