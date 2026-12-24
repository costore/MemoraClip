/* SPDX-License-Identifier: Apache-2.0 */
#include "ota_gate.h"
#include <assert.h>
#include <errno.h>
#include <stdio.h>
#include <string.h>

static void locked(struct ota_gate *g, unsigned epoch, int64_t now)
{
	assert(!ota_gate_allow(g, epoch, now, OTA_DENY));
	assert(!ota_gate_allow(g, epoch, now, OTA_UPLOAD));
	assert(!ota_gate_allow(g, epoch, now, OTA_SELECT));
	assert(!ota_gate_allow(g, epoch, now, OTA_RESET));
}

static void arm(struct ota_gate *g, unsigned epoch, int64_t now)
{
	assert(ota_gate_challenge(g, epoch, now, 1234) == 0);
	assert(ota_gate_confirm(g, epoch, now + 1, "001234") == 0);
	assert(!g->pin[0]);
}

int main(void)
{
	struct ota_gate g = {0};
	assert(ota_gate_challenge(&g, 0, 0, 0) < 0);
	assert(!ota_gate_allow(&g, 0, 0, OTA_INSPECT));
	assert(ota_gate_allow(&g, 8, 0, OTA_INSPECT));
	locked(&g, 8, 0);
	assert(ota_gate_challenge(&g, 8, 0, 1234) == 0);
	locked(&g, 8, 1);
	assert(ota_gate_confirm(&g, 9, 1, "001234") < 0);
	locked(&g, 9, 1);
	assert(ota_gate_challenge(&g, 9, 5, 1234) == 0);
	assert(ota_gate_confirm(&g, 9, 60005, "001234") < 0);
	locked(&g, 9, 60006);
	for (unsigned i = 0; i < 3; i++) {
		unsigned conn = 10 + i;
		assert(!ota_gate_challenge(&g, conn, 61000, 1234));
		assert(ota_gate_confirm(&g, conn, 61001, "000000") < 0);
		ota_gate_lock(&g); /* disconnect must not reset attempt counter */
	}
	assert(ota_gate_challenge(&g, 16, 62000, 1234) == -EAGAIN);
	arm(&g, 16, 400000);
	locked(&g, 16, 460001); /* unused permission expires */
	arm(&g, 16, 500000);
	assert(!ota_gate_allow(&g, 16, 500010, OTA_DENY));
	assert(ota_gate_allow(&g, 16, 500020, OTA_UPLOAD));
	assert(ota_gate_allow(&g, 16, 583020, OTA_SELECT));
	assert(ota_gate_allow(&g, 16, 583021, OTA_RESET));
	locked(&g, 16, 583022);
	assert(ota_gate_confirm(&g, 16, 583023, "001234") < 0);
	arm(&g, 16, 600000);
	assert(ota_gate_allow(&g, 16, 600001, OTA_UPLOAD));
	locked(&g, 16, 690001);
	arm(&g, 17, 700000);
	for (int i = 0; i < 20; i++)
		assert(ota_gate_allow(&g, 17, 700001 + i * 60000, OTA_UPLOAD));
	locked(&g, 17, 1900001);
	arm(&g, 17, 2000000);
	locked(&g, 18, 2000001);
	locked(&g, 17, 2000002);
	puts("BLE OTA gate: locked, expiry, PIN, backoff, epoch, single reset PASS");
	return 0;
}
