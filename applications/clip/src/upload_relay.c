/* SPDX-License-Identifier: Apache-2.0 */
#include "upload_relay.h"
#include "ble.h"
#include "upload_config.h"
#include <errno.h>
#include <string.h>
#include <zephyr/kernel.h>
#include <zephyr/sys/byteorder.h>

enum { OFFER = 0xa1, STOP, OPEN, CLOSE, DATA, LINK_OFFER, REQUEST_OFFER };
enum { HEADER = 8, LEASE_MS = 45000, MTU_LIMIT = 180, MAX_DATAGRAM = 1200 };

/* Only PSK handshake flights and 37-byte Clip ACKs travel back. Keep the
 * queue bounded, including on minimum-MTU links. A lost datagram is retried
 * by DTLS / Clip, exactly as it would be on Wi-Fi. */
static K_MUTEX_DEFINE(relay_lock);
#ifdef __ZEPHYR__
static K_SEM_DEFINE(received, 0, 1);
#endif
static struct {
	uint32_t epoch, refreshed;
	uint8_t destination[14]; /* Service ID, UDP port, recorder ID */
	bool open, link_check;
	uint16_t channel;
	uint8_t head, count, sequence;
	uint16_t offset, total;
	struct {
		uint16_t length;
		uint8_t bytes[384];
	} rx[2];
} link_state;

/* The upload worker is the sole caller of open/send/receive/close. */
static uint32_t owner;
static uint16_t channel;
static uint8_t sequence;

static bool same_link(void)
{
	return link_state.epoch && link_state.epoch == ble_control_epoch();
}

static bool available(void)
{
	return same_link() && k_uptime_get_32() - link_state.refreshed < LEASE_MS;
}

bool upload_relay_offered(void)
{
	k_mutex_lock(&relay_lock, K_FOREVER);
	bool ready = same_link() && !link_state.link_check;
	k_mutex_unlock(&relay_lock);
	return ready;
}

bool upload_relay_connected(void)
{
	k_mutex_lock(&relay_lock, K_FOREVER);
	bool ready = link_state.open && available() && owner == link_state.epoch;
	k_mutex_unlock(&relay_lock);
	return ready;
}

static int append(const uint8_t *p, size_t n, uint32_t epoch)
{
	if (!epoch || epoch != ble_control_epoch() || !n) {
		return -EACCES;
	}
	if ((p[0] == OFFER || p[0] == LINK_OFFER) && n == 15) {
		bool check = p[0] == LINK_OFFER;
		bool fresh = !available() || link_state.link_check != check ||
			     memcmp(link_state.destination, p + 1, 14);
		if (fresh) {
			link_state.open = false;
			link_state.link_check = check;
			link_state.epoch = epoch;
			memcpy(link_state.destination, p + 1, 14);
		}
		link_state.refreshed = k_uptime_get_32();
		/* A link challenge must never wake automatic or live uploads. */
		return fresh && !check ? 1 : 0;
	}
	if (p[0] == STOP && n == 1 && epoch == link_state.epoch) {
		link_state.open = false;
		link_state.epoch = 0;
		return 0;
	}
	if (!available() || !link_state.open || n <= HEADER || p[0] != DATA ||
	    sys_get_be16(p + 1) != link_state.channel) {
		return -EINVAL;
	}
	const size_t offset = sys_get_be16(p + 4), total = sys_get_be16(p + 6);
	const unsigned slots = ARRAY_SIZE(link_state.rx);
	const unsigned slot = (link_state.head + link_state.count) % slots;
	if (link_state.count == slots || total > sizeof(link_state.rx[slot].bytes) ||
	    offset + n - HEADER > total) {
		return -EMSGSIZE;
	}
	if (!offset) {
		link_state.offset = 0;
		link_state.sequence = p[3];
		link_state.total = total;
	}
	if (p[3] != link_state.sequence || offset != link_state.offset || total != link_state.total) {
		return -EINVAL;
	}
	memcpy(link_state.rx[slot].bytes + offset, p + HEADER, n - HEADER);
	link_state.offset += n - HEADER;
	if (link_state.offset == total) {
		/* A complete reply from the bonded phone proves that the relay
		 * is still running, even with its foreground timer suspended. */
		if (!link_state.link_check) {
			link_state.refreshed = k_uptime_get_32();
		}
		link_state.rx[slot].length = total;
		link_state.count++;
		link_state.offset = 0;
#ifdef __ZEPHYR__
		k_sem_give(&received);
#endif
	}
	return 0;
}

int upload_relay_input(const uint8_t *p, size_t n, uint32_t epoch)
{
	/* Never hold this lock during a GATT call or while waiting for I/O. */
	k_mutex_lock(&relay_lock, K_FOREVER);
	int rc = append(p, n, epoch);
	k_mutex_unlock(&relay_lock);
	return rc;
}

static bool same_target(const uint8_t *grant, bool link_check)
{
	return grant[0] && link_state.link_check == link_check &&
	       !memcmp(link_state.destination, grant + GRANT_SERVER, 6) &&
	       !memcmp(link_state.destination + 6, grant + GRANT_DEVICE, 8);
}

static bool matches(const uint8_t *grant, bool link_check)
{
	return available() && same_target(grant, link_check);
}

bool upload_relay_can_request(const uint8_t *grant)
{
	k_mutex_lock(&relay_lock, K_FOREVER);
	bool ok = same_link() && same_target(grant, false);
	k_mutex_unlock(&relay_lock);
	return ok;
}

bool upload_relay_matches(const uint8_t *grant, bool link_check)
{
	k_mutex_lock(&relay_lock, K_FOREVER);
	bool ready = matches(grant, link_check);
	k_mutex_unlock(&relay_lock);
	return ready;
}

/* Only the worker waits, never the recorder or a GATT callback. A single
 * notification lets Core Bluetooth wake a suspended app when work arrives.
 * No periodic wakeups while idle. STOP and reconnect forget the old route. */
bool upload_relay_refresh(const uint8_t *grant, bool (*cancelled)(void))
{
	const uint32_t epoch = ble_control_epoch();
	const uint8_t request = REQUEST_OFFER;
	if (upload_relay_matches(grant, false)) {
		return true;
	}
	if (!epoch || !upload_relay_can_request(grant) ||
	    cancelled() || ble_relay_notify(&request, 1, epoch)) {
		return false;
	}
	const int64_t deadline = k_uptime_get() + 3000;
	while (!cancelled() && epoch == ble_control_epoch() && upload_relay_can_request(grant)) {
		if (upload_relay_matches(grant, false)) {
			return true;
		}
		if (k_uptime_get() >= deadline) {
			break;
		}
		k_sleep(K_MSEC(25));
	}
	return false;
}

bool upload_relay_open(const uint8_t *grant, bool link_check)
{
	k_mutex_lock(&relay_lock, K_FOREVER);
	bool ok = !link_state.open && matches(grant, link_check);
	if (ok) {
		owner = link_state.epoch;
		channel = ++link_state.channel;
		link_state.count = link_state.offset = 0;
		link_state.open = true;
	}
	k_mutex_unlock(&relay_lock);
	if (ok) {
		uint8_t start[] = {OPEN, channel >> 8, (uint8_t)channel};
		if (ble_relay_notify(start, sizeof(start), owner)) {
			upload_relay_close();
			return false;
		}
	}
	return ok;
}

void upload_relay_close(void)
{
	k_mutex_lock(&relay_lock, K_FOREVER);
	bool notify = link_state.open && available() && link_state.epoch == owner;
	link_state.open = false;
	link_state.count = link_state.offset = 0;
	k_mutex_unlock(&relay_lock);
	if (notify) {
		uint8_t end[] = {CLOSE, channel >> 8, (uint8_t)channel};
		(void)ble_relay_notify(end, sizeof(end), owner);
	}
	owner = 0;
}

int upload_relay_send(const uint8_t *data, size_t len, bool (*cancelled)(void))
{
	const uint16_t mtu = ble_relay_mtu();
	if (len == 0 || len > MAX_DATAGRAM || mtu < 23) {
		return -EMSGSIZE;
	}
	uint8_t fragment[MTU_LIMIT] = {DATA, channel >> 8, (uint8_t)channel, ++sequence,
				      0, 0, len >> 8, (uint8_t)len};
	const size_t payload = MIN(mtu - 3, MTU_LIMIT) - HEADER;
	for (size_t off = 0; off < len;) {
		const size_t n = MIN(len - off, payload);
		fragment[4] = off >> 8;
		fragment[5] = off;
		memcpy(fragment + HEADER, data + off, n);
		for (unsigned attempt = 0; ; attempt++) {
			if (cancelled() || !upload_relay_connected()) {
				return -ECANCELED;
			}
			int rc = ble_relay_notify(fragment, HEADER + n, owner);
			if (!rc) {
				break;
			}
			if (attempt >= 20 || (rc != -ENOMEM && rc != -EAGAIN && rc != -ENOBUFS)) {
				return rc;
			}
			k_sleep(K_MSEC(5));
		}
		off += n;
	}
	return 0;
}

int upload_relay_receive(uint8_t *buf, size_t len, uint32_t ms, bool (*cancelled)(void))
{
	int64_t until = k_uptime_get() + ms;
	while (!cancelled() && upload_relay_connected()) {
		k_mutex_lock(&relay_lock, K_FOREVER);
		if (link_state.count && link_state.open) {
			const unsigned i = link_state.head;
			const size_t n = link_state.rx[i].length;
			if (n <= len) {
				memcpy(buf, link_state.rx[i].bytes, n);
			}
			link_state.head = (i + 1) % ARRAY_SIZE(link_state.rx);
			link_state.count--;
			k_mutex_unlock(&relay_lock);
			return n <= len ? (int)n : -EMSGSIZE;
		}
		k_mutex_unlock(&relay_lock);
		int64_t remaining = until - k_uptime_get();
		if (remaining <= 0) {
			return -ETIMEDOUT;
		}
#ifdef __ZEPHYR__
		k_sem_take(&received, K_MSEC(MIN(remaining, 50)));
#else
		k_sleep(K_MSEC(MIN(remaining, 10)));
#endif
	}
	return -ECANCELED;
}
