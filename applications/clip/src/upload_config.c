/* SPDX-License-Identifier: Apache-2.0 */
#include "upload_config.h"
#include "upload_route.h"
#include <errno.h>
#include <stdlib.h>
#include <string.h>

/* The staging parser is also exercised by the host tests. */
static void wipe(void *data, size_t len)
{
	volatile unsigned char *p = data;

	while (len--) {
		*p++ = 0;
	}
}

void upload_stage_clear(struct upload_stage *stage)
{
	wipe(stage, sizeof(*stage));
}

static int digit(char c)
{
	if (c >= '0' && c <= '9') {
		return c - '0';
	}
	if (c >= 'a' && c <= 'f') {
		return c - 'a' + 10;
	}
	return -1;
}

int upload_stage_feed(struct upload_stage *s, uint32_t link, int64_t now, const char *args)
{
	char *end;
	unsigned long n;
	int error = -EINVAL;

	if (!link || !args) {
		goto fail;
	}
	if (!strncmp(args, "B,", 2)) {
		upload_stage_clear(s);
		if ((args[2] != 'T' && args[2] != 'H' && args[2] != 'R' && args[2] != 'N') ||
		    args[3] != ',' ||
		    args[4] < '0' || args[4] > '9') {
			goto fail;
		}
		n = strtoul(args + 4, &end, 10);
		if (*end || n < 2 || n > sizeof(s->data) || (args[2] == 'H' && n > 96) ||
		    (args[2] == 'T' && n < GRANT_SIZE) ||
		    (args[2] == 'N' && (n <= RENEWAL_TAG_SIZE || n > RENEWAL_TAG_SIZE + UPLOAD_HOST_MAX)) ||
		    (args[2] == 'R' && n != GRANT_SIZE + RENEWAL_TAG_SIZE)) {
			goto fail;
		}
		s->kind = args[2];
		s->expected = n;
		s->link = link;
		s->until = now + 60000;
		return 0;
	}
	if (s->link != link || now >= s->until) {
		error = -ETIMEDOUT;
		goto fail;
	}
	if (!strcmp(args, "C")) {
		if (s->received == s->expected) {
			if (s->kind == 'N' && !upload_name_valid((const char *)s->data,
							       s->expected - RENEWAL_TAG_SIZE)) {
				goto fail;
			}
			if (s->kind == 'T') {
				size_t len = s->expected - GRANT_SIZE;
				uint8_t route = s->data[GRANT_ROUTE];

				if (route == GRANT_ROUTE_DNS ?
				    !upload_name_valid((const char *)s->data + GRANT_SIZE, len) :
				    (len || route > GRANT_ROUTE_IPV4)) {
					goto fail;
				}
			}
			return 1;
		}
		goto fail;
	}
	if (strncmp(args, "D,", 2) || args[2] < '0' || args[2] > '9') {
		goto fail;
	}
	n = strtoul(args + 2, &end, 10);
	if (n != s->received || *end != ',' || !end[1]) {
		goto fail;
	}
	const char *p = end + 1;

	while (*p) {
		int hi = digit(p[0]), lo = digit(p[1]);

		if (hi < 0 || lo < 0 || s->received >= s->expected) {
			goto fail;
		}
		s->data[s->received++] = (uint8_t)((hi << 4) | lo);
		p += 2;
	}
	return 0;
fail:
	upload_stage_clear(s);
	return error;
}

int upload_profile_set(struct upload_config *cfg, const uint8_t *data, size_t len, unsigned *slot)
{
	if (cfg->count > UPLOAD_NETWORKS || !len || !data || data[0] == 0 || data[0] > 32 || data[0] + 1U > len ||
	    memchr(data + 1, 0, len - 1)) {
		return -EINVAL;
	}
	size_t n = data[0], key_len = len - n - 1;

	if ((key_len && key_len < 8) || key_len > 63) {
		return -EINVAL;
	}
	unsigned i;
	for (i = 0; i < cfg->count; ++i) {
		if (strlen(cfg->profiles[i].ssid) == n && !memcmp(cfg->profiles[i].ssid, data + 1, n)) {
			break;
		}
	}
	if (i == UPLOAD_NETWORKS) {
		return -ENOSPC;
	}
	struct upload_profile *profile = &cfg->profiles[i];

	memset(profile, 0, sizeof(*profile));
	memcpy(profile->ssid, data + 1, n);
	profile->open = key_len == 0;
	memcpy(profile->password, data + 1 + n, key_len);
	if (i == cfg->count) {
		cfg->count++;
	}
	if (slot) {
		*slot = i;
	}
	return 0;
}

int upload_profile_move(struct upload_config *cfg, unsigned from, unsigned to)
{
	if (cfg->count > UPLOAD_NETWORKS || from >= cfg->count || to >= cfg->count) {
		return -EINVAL;
	}
	struct upload_profile *p = cfg->profiles;
	struct upload_profile temp = p[from];

	if (from < to) {
		memmove(p + from, p + from + 1, (to - from) * sizeof(*p));
	} else if (from > to) {
		memmove(p + to + 1, p + to, (from - to) * sizeof(*p));
	}
	p[to] = temp;
	wipe(&temp, sizeof(temp));
	return 0;
}

int upload_profile_delete(struct upload_config *cfg, unsigned n)
{
	if (cfg->count > UPLOAD_NETWORKS || n >= cfg->count) {
		return -EINVAL;
	}
	struct upload_profile *p = cfg->profiles;

	memmove(p + n, p + n + 1, (cfg->count - n - 1) * sizeof(*p));
	memset(p + --cfg->count, 0, sizeof(*p));
	return 0;
}

int upload_import_legacy(struct upload_config *cfg, const char *ssid, const char *psk)
{
	if (cfg->count || cfg->automatic || cfg->grant[0] || !ssid || !psk) {
		return -EINVAL;
	}
	if (!*ssid) {
		return 0;
	}
	struct upload_profile *p = &cfg->profiles[0];
	const char *end = memchr(ssid, 0, sizeof(p->ssid));
	const char *key_end = memchr(psk, 0, sizeof(p->password));

	if (!end || !key_end) {
		return -EINVAL;
	}
	memcpy(p->ssid, ssid, end - ssid + 1);
	memcpy(p->password, psk, key_end - psk + 1);
	cfg->count = 1;
	return 0;
}

static uint32_t read_be(const uint8_t *v)
{
	return (uint32_t)v[0] << 24 | (uint32_t)v[1] << 16 | (uint32_t)v[2] << 8 | v[3];
}

int upload_config_validate(const struct upload_config *cfg, const uint8_t device[8])
{
	if (cfg->version != 1 || cfg->count > UPLOAD_NETWORKS || cfg->automatic > 1 ||
	    (cfg->flags && ((cfg->flags != UPLOAD_LIVE && cfg->flags != UPLOAD_LIVE_OFF) || !cfg->automatic))) {
		return -EINVAL;
	}
	for (int i = 0; i < cfg->count; i++) {
		const struct upload_profile *p = &cfg->profiles[i];

		if (!p->ssid[0] || p->ssid[32] || p->password[63] || p->open > 1 ||
		    (p->open && p->password[0])) {
			return -EINVAL;
		}
		for (int j = 0; j < i; j++) {
			if (!strcmp(p->ssid, cfg->profiles[j].ssid)) {
				return -EINVAL;
			}
		}
		/* Retain a legacy profile even when its key is not usable by our
		 * WPA2 STA. The join path rejects keys outside 8..63 bytes. */
	}
	const uint8_t *g = cfg->grant;
	static const uint8_t zero[GRANT_SIZE];

	if (g[GRANT_ROUTE] == GRANT_ROUTE_DNS) {
		if (!memcmp(g + GRANT_SERVER, zero, 4) || cfg->hostname[UPLOAD_HOST_MAX] ||
		    !upload_name_valid(cfg->hostname, strlen(cfg->hostname))) {
			return -EINVAL;
		}
	} else if (cfg->hostname[0] || (g[0] && (!g[GRANT_SERVER] ||
		   g[GRANT_SERVER] == 127 || g[GRANT_SERVER] >= 224))) {
		return -EINVAL;
	}
	if (!g[0]) {
		return cfg->automatic || memcmp(g, zero, GRANT_SIZE) ? -EINVAL : 0;
	}
	uint32_t start = read_be(g + GRANT_ISSUED);
	uint32_t end = read_be(g + GRANT_EXPIRES);

	if (g[0] != 1 || g[GRANT_ROUTE] > GRANT_ROUTE_DNS ||
	    (!g[6] && !g[7]) || !start || end <= start || end - start > 365U * 86400 ||
	    memcmp(g + GRANT_DEVICE, device, 8) || !memcmp(g + GRANT_SCOPE, zero, 16) ||
	    !memcmp(g + GRANT_HANDLE, zero, 16) || !memcmp(g + GRANT_KEY, zero, 32)) {
		return -EINVAL;
	}
	return 0;
}
