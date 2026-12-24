/* SPDX-License-Identifier: Apache-2.0 */
/* Exercise the production radio startup waits with a virtual clock. */
#include <assert.h>
#include <errno.h>
#include <stdbool.h>
#include <stdint.h>
#include <stdio.h>

struct net_if { bool up; };
static unsigned now, ready_at, cancel_at, starts, parks;
static bool wifi_ready, rpu_state_suspect;
static int wifi_ready_sem;
#define K_MSEC(ms) (ms)
#define K_SECONDS(s) (1000 * (s))
#define LOG_ERR(...) ((void)0)
#define LOG_WRN(...) ((void)sizeof(printf(__VA_ARGS__)))
#define wifi_note(...) ((void)0)
static inline int64_t k_uptime_get(void) { return now; }
static inline void k_sleep(unsigned ms) { now += ms; }
bool transfer_cancelled(void) { return now >= cancel_at; }
static inline bool net_if_is_admin_up(struct net_if *iface) { return iface->up; }
static inline int net_if_up(struct net_if *iface) { starts++; iface->up = true; return 0; }
static inline int net_if_down(struct net_if *iface) { iface->up = false; return 0; }
static inline void wifi_rpu_park_pins(void) { parks++; }
static inline void k_sem_reset(int *s) { assert(s == &wifi_ready_sem); }
static int k_sem_take(int *s, unsigned ms)
{
	assert(s == &wifi_ready_sem && ms);
	if (now + ms >= ready_at) {
		now = ready_at;
		wifi_ready = true;
		return 0;
	}
	now += ms;
	return -EAGAIN;
}

#include "wifi_ready.inc"

int main(void)
{
	struct net_if iface = {0};
	ready_at = UINT32_MAX;
	cancel_at = 350;
	assert(wifi_iface_up(&iface) == -ECANCELED);
	assert(!iface.up && now <= 450 && parks == 1 && !rpu_state_suspect);
	now = 0;
	cancel_at = UINT32_MAX;
	assert(wifi_iface_up(&iface) == -ETIMEDOUT);
	assert(!iface.up && now == 8000 && parks == 2 && rpu_state_suspect);
	now = 0;
	cancel_at = 350;
	assert(wifi_rpu_cold_boot(&iface) == -ECANCELED);
	assert(!iface.up && starts == 2);
	now = 0;
	cancel_at = 2250;
	assert(wifi_rpu_cold_boot(&iface) == -ECANCELED);
	assert(!iface.up && now <= 2350 && starts == 3);
	now = 0;
	cancel_at = UINT32_MAX;
	ready_at = 9570;
	assert(!wifi_rpu_cold_boot(&iface));
	assert(iface.up && now == ready_at && !rpu_state_suspect && starts == 4);
	puts("Wi-Fi ready: cancel, timeout, cold boot, slow successful startup PASS");
}
