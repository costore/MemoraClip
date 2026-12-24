/* SPDX-License-Identifier: Apache-2.0 */
#include "upload_relay.h"
#include "upload_config.h"
#include <assert.h>
#include <errno.h>
#include <stdio.h>
#include <string.h>

static uint32_t epoch = 42;
static uint16_t mtu = 23;
static int64_t clock_ms;
static unsigned delivered;
static unsigned wakeups;
static const uint8_t *response;
static uint8_t channel[2], datagram[1200];
static bool cancelled(void) { return false; }
uint32_t ble_control_epoch(void) { return epoch; }
uint16_t ble_relay_mtu(void) { return mtu; }
int64_t k_uptime_get(void) { return clock_ms; }
void k_sleep(int n) { clock_ms += n; }
int ble_relay_notify(const uint8_t *packet, size_t n, uint32_t link)
{
	assert(link == epoch && n <= mtu - 3U);
	if (packet[0] == 0xa7) {
		assert(n == 1);
		wakeups++;
		if (response) {
			assert(upload_relay_input(response, 15, link) == 1);
		}
	} else if (packet[0] == 0xa3) {
		assert(n == 3);
		memcpy(channel, packet + 1, 2);
	} else if (packet[0] == 0xa5) {
		assert(n > 8 && !memcmp(channel, packet + 1, 2));
		assert(packet[4] * 256U + packet[5] == delivered);
		assert(packet[6] * 256U + packet[7] == sizeof(datagram));
		assert(!memcmp(packet + 8, datagram + delivered, n - 8));
		delivered += n - 8;
	} else {
		assert(n == 3 && packet[0] == 0xa4);
	}
	return 0;
}

int main(void)
{
	uint8_t grant[GRANT_SIZE] = {1}, result[384];
	uint8_t offer[] = {0xa1, 192,0,2,1, 1,187, 1,2,3,4,5,6,7,8};
	memcpy(grant + GRANT_SERVER, offer + 1, 6);
	memcpy(grant + GRANT_DEVICE, offer + 7, 8);
	assert(!upload_relay_offered());
	assert(upload_relay_input(offer, sizeof(offer), epoch - 1) < 0);
	assert(upload_relay_input(offer, sizeof(offer) - 1, epoch) < 0);
	assert(upload_relay_input(offer, sizeof(offer), epoch) == 1);
	assert(upload_relay_input(offer, sizeof(offer), epoch) == 0);
	assert(upload_relay_offered());
	grant[GRANT_DEVICE] ^= 1;
	assert(!upload_relay_open(grant, false));
	grant[GRANT_DEVICE] ^= 1;
	grant[GRANT_PORT] ^= 1;
	assert(!upload_relay_open(grant, false));
	grant[GRANT_PORT] ^= 1;
	for (unsigned i = 0; i < sizeof(datagram); ++i)
		datagram[i] = (uint8_t)i;
	assert(upload_relay_open(grant, false));
	for (mtu = 23; mtu <= 517; mtu += 19) {
		delivered = 0;
		assert(!upload_relay_send(datagram, sizeof(datagram), cancelled));
		assert(delivered == sizeof(datagram));
	}
	uint8_t part[] = {0xa5, channel[0], channel[1], 2, 0,0,0,7, 'a','b','c'};
	uint8_t tail[] = {0xa5, channel[0], channel[1], 2, 0,3,0,7, 'd','e','f','g'};
	assert(upload_relay_input(tail, sizeof(tail), epoch) < 0);
	assert(!upload_relay_input(part, sizeof(part), epoch));
	tail[3]++;
	assert(upload_relay_input(tail, sizeof(tail), epoch) < 0);
	tail[3]--;
	assert(!upload_relay_input(tail, sizeof(tail), epoch));
	assert(upload_relay_receive(result, sizeof(result), 10, cancelled) == 7);
	assert(!memcmp(result, "abcdefg", 7));
	/* iOS timers can be suspended while Core Bluetooth is delivering
	 * replies. The original, same-link path must survive a long transfer. */
	for (int i = 0; i < 12; ++i) {
		clock_ms += 20000;
		assert(upload_relay_connected());
		assert(!upload_relay_input(part, sizeof(part), epoch));
		assert(!upload_relay_input(tail, sizeof(tail), epoch));
		assert(upload_relay_receive(result, sizeof(result), 10, cancelled) == 7);
	}
	assert(upload_relay_receive(result, sizeof(result), 10, cancelled) == -ETIMEDOUT);
	assert(!upload_relay_input(part, sizeof(part), epoch));
	upload_relay_close();
	assert(upload_relay_open(grant, false));
	assert(upload_relay_input(tail, sizeof(tail), epoch) < 0);
	epoch++;
	assert(!upload_relay_connected() && !upload_relay_offered());
	assert(!upload_relay_can_request(grant) && !upload_relay_refresh(grant, cancelled));
	assert(upload_relay_input(part, sizeof(part), epoch - 1) < 0);
	upload_relay_close();
	assert(upload_relay_input(offer, sizeof(offer), epoch) == 1);
	clock_ms += 61000;
	assert(upload_relay_offered() && !upload_relay_matches(grant, false));
	assert(!upload_relay_open(grant, false));
	assert(!wakeups);
	grant[GRANT_PORT] ^= 1;
	assert(!upload_relay_refresh(grant, cancelled) && !wakeups);
	grant[GRANT_PORT] ^= 1;
	const int64_t start = clock_ms;
	assert(upload_relay_can_request(grant));
	assert(!upload_relay_refresh(grant, cancelled));
	assert(wakeups == 1 && clock_ms - start == 3000);
	assert(!upload_relay_open(grant, false));
	response = offer;
	assert(upload_relay_refresh(grant, cancelled) && wakeups == 2);
	assert(upload_relay_open(grant, false));
	assert(!upload_relay_input((uint8_t[]){0xa2}, 1, epoch));
	assert(!upload_relay_connected() && !upload_relay_offered());
	assert(!upload_relay_refresh(grant, cancelled) && wakeups == 2);
	/* A phone being linked can move a server check, never open the normal
	 * recording path or wake the upload queue before linking completes. */
	offer[0] = 0xa6;
	assert(upload_relay_input(offer, sizeof(offer), epoch) == 0);
	assert(!upload_relay_offered() && !upload_relay_open(grant, false));
	assert(!upload_relay_matches(grant, false) && upload_relay_matches(grant, true));
	assert(!upload_relay_refresh(grant, cancelled) && wakeups == 2);
	assert(upload_relay_open(grant, true));
	assert(upload_relay_connected());
	upload_relay_close();
	assert(!upload_relay_connected());
	assert(!upload_relay_input((uint8_t[]){0xa2}, 1, epoch));
	puts("BLE relay: 240s without phone timers, target and epoch binding, fragmentation, stale traffic, expiry and stop PASS");
}
