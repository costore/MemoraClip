/* SPDX-License-Identifier: Apache-2.0 */
#ifndef CLIP_UPLOAD_ROUTE_H
#define CLIP_UPLOAD_ROUTE_H

#include <stdbool.h>
#include <stdint.h>
#include <stddef.h>
#include "upload_config.h"

/* The numeric service identifier in the grant is independent of the
 * current network address. DNS failures never fall back to that value. */
static inline const char *upload_route_name(const struct upload_config *cfg)
{
	const uint8_t *g = cfg->grant;

	if (g[GRANT_ROUTE] == GRANT_ROUTE_DNS) {
		return cfg->hostname;
	}
	/* An already installed compact grant uses the original cloud name. */
	uint16_t port = (g[GRANT_PORT] << 8) | g[GRANT_PORT + 1];
	return g[GRANT_ROUTE] == 0 && port == 443 ? "clip.costore.cc" : NULL;
}

/* Accept the exact canonical wire value. In particular, a NUL in a staged
 * name may not silently turn it into another name or an IPv4 literal. */
static inline bool upload_name_valid(const char *host, size_t len)
{
	size_t label = 0;
	bool named = false;

	if (!len || len > UPLOAD_HOST_MAX) {
		return false;
	}
	for (size_t i = 0; i < len; ++i) {
		char c = host[i];
		if (c == '.') {
			if (!label || host[i - 1] == '-') {
				return false;
			}
			label = 0;
			continue;
		}
		if ((c >= 'a' && c <= 'z') || (c == '-' && label)) {
			named = true;
		} else if (c < '0' || c > '9') {
			return false;
		}
		if (++label > 63) {
			return false;
		}
	}
	return named && label && host[len - 1] != '-';
}

/* Never send a production ClientHello to a loopback, local, carrier NAT,
 * link-local or multicast address returned by a captive portal. */
static inline bool upload_route_public(const uint8_t a[4])
{
	return a[0] != 0 && a[0] != 10 && a[0] != 127 && a[0] < 224 &&
	       !(a[0] == 100 && (a[1] & 0xc0) == 64) &&
	       !(a[0] == 169 && a[1] == 254) &&
	       !(a[0] == 172 && (a[1] & 0xf0) == 16) &&
	       !(a[0] == 192 && a[1] == 168);
}
#endif
