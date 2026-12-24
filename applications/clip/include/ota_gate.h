/* SPDX-License-Identifier: Apache-2.0 */
#ifndef CLIP_OTA_GATE_H
#define CLIP_OTA_GATE_H

#include <stdbool.h>
#include <stdint.h>

/* No persistent unlock. The caller serializes access and supplies uptime in
 * milliseconds and the nonzero epoch of the single encrypted BLE connection. */
struct ota_gate {
	uint32_t epoch;
	char pin[7];
	uint8_t failures;
	bool armed;
	int64_t deadline, limit, cooldown;
};

enum ota_operation {
	OTA_DENY, OTA_INSPECT, OTA_UPLOAD, OTA_SELECT, OTA_RESET,
};

void ota_gate_lock(struct ota_gate *g);
int ota_gate_challenge(struct ota_gate *g, uint32_t epoch, int64_t now, uint32_t random);
int ota_gate_confirm(struct ota_gate *g, uint32_t epoch, int64_t now, const char *pin);
bool ota_gate_allow(struct ota_gate *g, uint32_t epoch, int64_t now, enum ota_operation op);

#endif
