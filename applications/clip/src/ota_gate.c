/* SPDX-License-Identifier: Apache-2.0 */
#include "ota_gate.h"
#include <errno.h>
#include <string.h>

static void forget_pin(struct ota_gate *g)
{
	/* Erase the local copy even when a comparison is optimized away. */
	volatile char *p = g->pin;
	for (unsigned i = 0; i < sizeof(g->pin); ++i) {
		p[i] = 0;
	}
}

void ota_gate_lock(struct ota_gate *g)
{
	g->epoch = 0;
	g->deadline = g->limit = 0;
	g->armed = false;
	forget_pin(g);
	/* Reconnecting or requesting a new code cannot reset rate limiting. */
}

int ota_gate_challenge(struct ota_gate *g, uint32_t epoch, int64_t now, uint32_t random)
{
	if (!epoch) {
		return -EPERM;
	}
	if (now < g->cooldown) {
		return -EAGAIN;
	}
	ota_gate_lock(g);
	g->epoch = epoch;
	for (unsigned i = 6; i > 0; --i) {
		g->pin[i - 1] = '0' + random % 10;
		random /= 10;
	}
	g->deadline = now + 60000;
	return 0;
}

static bool current(struct ota_gate *g, uint32_t epoch, int64_t now)
{
	if (!epoch || epoch != g->epoch || now >= g->deadline || (g->armed && now >= g->limit)) {
		ota_gate_lock(g);
		return false;
	}
	return true;
}

int ota_gate_confirm(struct ota_gate *g, uint32_t epoch, int64_t now, const char *pin)
{
	if (!current(g, epoch, now) || g->armed || !g->pin[0]) {
		return -ETIMEDOUT;
	}
	uint8_t diff = 1;

	if (pin && strlen(pin) == 6) {
		diff = 0;
		for (unsigned i = 0; i < 6; i++) {
			diff |= pin[i] ^ g->pin[i];
		}
	}
	if (diff) {
		if (++g->failures >= 3) {
			ota_gate_lock(g);
			g->failures = 0;
			g->cooldown = now + 300000;
		}
		return -EPERM;
	}
	g->failures = 0;
	forget_pin(g);
	g->armed = true;
	g->deadline = now + 60000;
	g->limit = now + 1200000;
	return 0;
}

bool ota_gate_allow(struct ota_gate *g, uint32_t epoch, int64_t now, enum ota_operation op)
{
	bool valid = current(g, epoch, now);
	if (op == OTA_INSPECT) {
		return epoch != 0;
	}
	if (!valid || !g->armed) {
		return false;
	}
	switch (op) {
	case OTA_UPLOAD:
	case OTA_SELECT:
		g->deadline = now + 90000;
		return true;
	case OTA_RESET:
		ota_gate_lock(g);
		return true;
	default:
		return false;
	}
}
