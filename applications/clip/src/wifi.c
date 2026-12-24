/*
 * Copyright (c) 2025 Seeed Technology Co., Ltd.
 *
 * SPDX-License-Identifier: Apache-2.0
 */

#include <zephyr/kernel.h>
#include <zephyr/logging/log.h>
#include <zephyr/net/net_mgmt.h>
#include <zephyr/net/wifi_mgmt.h>
#include <zephyr/net/net_event.h>
#include <zephyr/net/net_if.h>
#include <zephyr/net/net_ip.h>
#include <zephyr/net/dhcpv4_server.h>
#include <zephyr/net/hostname.h>
#include <mbedtls/platform_util.h>
#include <ctype.h>
#include <stdio.h>
#include <stdarg.h>
#include <string.h>
#include <net/wifi_ready.h>
#include <zephyr/net/dhcpv4.h>
#include <zephyr/sys/sys_heap.h>
#include <zephyr/drivers/wifi/nrf_wifi/bus/rpu_hw_if.h>
#include "wifi.h"
#include "config.h"
#include "clip_event.h"
#include "ble.h"
#include "display.h"
#include "transfer.h"
#include "upload_config.h"
#include "battery.h"
#include <zephyr/sys/atomic.h>


#ifdef CONFIG_NRF70_SR_COEX
#include <coex.h>
#endif

LOG_MODULE_REGISTER(wifi, CONFIG_CLIP_LOG_LEVEL);

/* Only explicit Clip scans enter the result cache. */
#define WIFI_SCAN_MGMT_EVENTS (NET_EVENT_WIFI_SCAN_RESULT | NET_EVENT_WIFI_SCAN_DONE)

/* One callback per (layer, layer code): net_mgmt delivers an event only
 * to a callback whose mask has EXACTLY the event's layer AND layer code
 * (mgmt_run_slist_callbacks compares the two fields with ==). WiFi results
 * are L2/code-WIFI and the address event is L3/code-IPv4, so the former
 * combined mask matched NEITHER: the STA callback never ran, every
 * association "timed out" and no lease event was ever seen. */
#define WIFI_STA_MGMT_EVENTS (NET_EVENT_WIFI_CONNECT_RESULT | \
			       NET_EVENT_WIFI_DISCONNECT_RESULT)
#define WIFI_STA_IPV4_EVENTS (NET_EVENT_IPV4_ADDR_ADD)

/* Only a DHCP lease on the Wi-Fi interface can make the STA usable. */
static volatile bool lease_valid;
static volatile bool lease_requested;
static volatile bool wifi_ready;

/* Only STA is available. The transfer worker owns the profile until
 * wifi_wait_ops_done() completes. */
static struct upload_profile active_profile;

void wifi_select_profile(const struct upload_profile *profile)
{
    if (profile) {
        active_profile = *profile;
    } else {
        mbedtls_platform_zeroize(&active_profile, sizeof(active_profile));
    }
}

static volatile bool sta_link_up;  /* STA mode: associated (mgmt thread writes) */
static int sta_assoc_status;    /* last CONNECT_RESULT status (diag) */
static char sta_ip[INET_ADDRSTRLEN];
/* STA event diagnostics (AT+WSTA=diag): what the handler actually saw. */
static uint16_t sta_ev_conn;    /* CONNECT_RESULT events */
static uint16_t sta_ev_disc;    /* DISCONNECT_RESULT events */
static uint16_t sta_ev_addr;    /* DHCP lease events */
static int sta_conn_ms;         /* request -> CONNECT_RESULT */
static int64_t sta_t_req;       /* last CONNECT request time */
/* Call counters for AT+WSTA=diag (which paths actually ran). */
static uint16_t wifi_on_calls;
static uint16_t wifi_off_calls;
static uint16_t sta_connect_calls;

/* AT+WSCAN probe state (filled by the mgmt event handler). */
static bool scan_probe_on;
static volatile bool scan_probe_done;
static bool scan_probe_hit;
static uint16_t scan_probe_cnt;
static int8_t scan_probe_best_rssi;
static int scan_probe_status;
static int8_t scan_hit_rssi;
static uint8_t scan_hit_band;
static uint8_t scan_hit_ch;
static uint8_t scan_hit_sec;
static uint8_t scan_hit_mfp;

/* The networks AT+WSCAN lists, one entry per SSID and strongest first. An
 * entry is the network's strongest BSS: a network that broadcasts on both
 * bands appears once, as the stronger BSS. */
#define WIFI_SCAN_MAX_NETS 14
static struct wifi_scan_net scan_nets[WIFI_SCAN_MAX_NETS];
static uint8_t scan_net_count;
static volatile bool scan_list_want;   /* set by the AT thread, read in the event handler */
static int64_t scan_list_at = -1;      /* when the last scan that filled the list ended */

/* An SSID is any 32 bytes. The list carries only what a phone can show and
 * send back as escaped JSON text: printable
 * and valid UTF-8. */
static bool ssid_text_ok(const uint8_t *s, uint8_t len)
{
	for (uint8_t i = 0; i < len; i++) {
		uint8_t c = s[i];
		uint8_t follow;

		if (c < 0x80) {
			if (c < 0x20 || c > 0x7e) {
				return false;
			}
			continue;
		}
		if (c < 0xc2 || c > 0xf4) {
			return false;
		}
		follow = c < 0xe0 ? 1 : c < 0xf0 ? 2 : 3;
		if (i + follow >= len) {
			return false;
		}
		/* Overlong forms, UTF-16 surrogates and anything past U+10FFFF. */
		if ((c == 0xe0 && s[i + 1] < 0xa0) || (c == 0xed && s[i + 1] >= 0xa0) ||
		    (c == 0xf0 && s[i + 1] < 0x90) || (c == 0xf4 && s[i + 1] >= 0x90)) {
			return false;
		}
		while (follow-- > 0) {
			if ((s[++i] & 0xc0) != 0x80) {
				return false;
			}
		}
	}
	return true;
}

static void scan_net_fill(struct wifi_scan_net *e, const struct wifi_scan_result *r,
			  uint8_t len)
{
	memcpy(e->ssid, r->ssid, len);
	e->ssid[len] = '\0';
	e->rssi = r->rssi;
	e->band = r->band;
	e->channel = r->channel;
	e->security = (uint8_t)r->security;
	e->mfp = (uint8_t)r->mfp;
}

/* Entry i may be stronger than the ones above it: move it up. */
static void scan_list_raise(uint8_t i)
{
	while (i > 0 && scan_nets[i - 1].rssi < scan_nets[i].rssi) {
		struct wifi_scan_net above = scan_nets[i - 1];

		scan_nets[i - 1] = scan_nets[i];
		scan_nets[i] = above;
		i--;
	}
}

static void scan_list_add(const struct wifi_scan_result *r)
{
	uint8_t len = MIN(r->ssid_length, WIFI_SSID_MAX_LEN);
	uint8_t i;

	if (len == 0 || !ssid_text_ok(r->ssid, len)) {
		return;   /* hidden, or not text a phone can show */
	}
	for (i = 0; i < scan_net_count; i++) {
		struct wifi_scan_net *e = &scan_nets[i];

		if (strlen(e->ssid) != len || memcmp(e->ssid, r->ssid, len) != 0) {
			continue;
		}
		/* Another BSS of a listed network, its other band included: the
		 * entry describes the stronger one. */
		if (r->rssi > e->rssi) {
			scan_net_fill(e, r, len);
			scan_list_raise(i);
		}
		return;
	}
	if (scan_net_count == WIFI_SCAN_MAX_NETS) {
		if (scan_nets[scan_net_count - 1].rssi >= r->rssi) {
			return;   /* weaker than everything kept */
		}
		scan_net_count--;
	}
	scan_net_fill(&scan_nets[scan_net_count++], r, len);
	scan_list_raise(scan_net_count - 1);
}

/* Set when an AP request timed out or a disable never answered: the RPU
 * is then in an unknown state and the next bring-up must cold-boot it
 * instead of trusting the interface. Without this, an AP_ENABLE sent to
 * a wedged RPU never answers (no result event) and every retry fails. */
static bool rpu_state_suspect;

/* Last bring-up outcome, exposed by AT+WIFI? as "last_error" — there is
 * no console in the field. Written at every failure point of the STA/AP
 * bring-up, cleared on success. */
static char wifi_last_err[40];

static void wifi_note(const char *fmt, ...)
{
	va_list ap;

	va_start(ap, fmt);
	vsnprintf(wifi_last_err, sizeof(wifi_last_err), fmt, ap);
	va_end(ap);
}

const char *wifi_get_last_error(void)
{
	return wifi_last_err;
}

static struct net_mgmt_event_callback wifi_mgmt_cb;
static struct net_mgmt_event_callback wifi_sta_mgmt_cb;
static struct net_mgmt_event_callback wifi_sta_ipv4_cb;
static K_SEM_DEFINE(wifi_ready_sem, 0, 1);
static K_SEM_DEFINE(sta_connected_sem, 0, 1);
static K_SEM_DEFINE(sta_disconnected_sem, 0, 1);
static K_SEM_DEFINE(sta_addr_sem, 0, 1);

/* ---- Switching the Wi-Fi off when nobody uses it ----
 *
 * One rule for both modes: on battery the Wi-Fi goes off
 * CONFIG_CLIP_WIFI_IDLE_TIMEOUT_S after the last thing that used it — a
 * command or a file frame over UDP (a heartbeat does not count), a client
 * joining or leaving the access point — whether
 * or not a station is associated (an access point that nobody talks to is
 * wasted power with a phone on it too, and a STA session used to stay up
 * until the router or the user ended it). While the charger supplies the
 * device it stays up. Below the floor that refuses AT+WIFI=on an open session
 * closes after WIFI_LOW_BATT_IDLE_S without a transfer; a transfer in
 * progress finishes first.
 *
 * It used to be an AP-only 3-minute timer that a connected client cancelled. */
#define WIFI_LOW_BATT_IDLE_S 30
#define WIFI_BUSY_RECHECK    K_SECONDS(2)

static atomic_t wifi_idle_mark;    /* k_uptime_get_32() of the last use */
static uint16_t wifi_idle_offs;    /* switched off for idling so far */

static void wifi_idle_handler(struct k_work *work);
static K_WORK_DELAYABLE_DEFINE(wifi_idle_work, wifi_idle_handler);

static void cancel_wifi_timeout(void)
{
	k_work_cancel_delayable(&wifi_idle_work);
	/* No session, no last use: the next session starts its own count even
	 * when it comes within the throttle of wifi_activity_touch(). */
	atomic_set(&wifi_idle_mark, 0);
}

void wifi_activity_touch(void)
{
	int32_t now = (int32_t)k_uptime_get_32();

	if (!lease_valid || CONFIG_CLIP_WIFI_IDLE_TIMEOUT_S <= 0) {
		return;
	}
	/* Once a second is often enough: this runs for every frame of a transfer. */
	if ((int32_t)(now - atomic_get(&wifi_idle_mark)) < MSEC_PER_SEC) {
		return;
	}
	atomic_set(&wifi_idle_mark, now);
	k_work_reschedule(&wifi_idle_work,
			  K_SECONDS(battery_wifi_allowed() ? CONFIG_CLIP_WIFI_IDLE_TIMEOUT_S
							   : WIFI_LOW_BATT_IDLE_S));
}

uint16_t wifi_idle_off_count(void)
{
	return wifi_idle_offs;
}

void wifi_battery_changed(void)
{
	/* The poll that saw the battery fall below the floor: look again now
	 * instead of at the end of the (much longer) idle period. */
	if (lease_valid && !battery_wifi_allowed()) {
		k_work_reschedule(&wifi_idle_work, K_NO_WAIT);
	}
}

static void wifi_idle_handler(struct k_work *work)
{
	int32_t idle_ms;
	uint32_t limit_ms;
	bool low;

	ARG_UNUSED(work);
	if (!lease_valid || CONFIG_CLIP_WIFI_IDLE_TIMEOUT_S <= 0) {
		return;
	}

	if (battery_vbus_present()) {
		/* On the charger it stays up for as long as it is wanted; the
		 * count starts afresh when the cable is pulled. */
		atomic_set(&wifi_idle_mark, (int32_t)k_uptime_get_32());
		k_work_reschedule(&wifi_idle_work, K_SECONDS(CONFIG_CLIP_WIFI_IDLE_TIMEOUT_S));
		return;
	}
	if (transfer_is_active()) {
		k_work_reschedule(&wifi_idle_work, WIFI_BUSY_RECHECK);
		return;
	}

	idle_ms = (int32_t)k_uptime_get_32() - atomic_get(&wifi_idle_mark);
	low = !battery_wifi_allowed();
	limit_ms = (low ? WIFI_LOW_BATT_IDLE_S : CONFIG_CLIP_WIFI_IDLE_TIMEOUT_S) * MSEC_PER_SEC;
	if ((uint32_t)idle_ms < limit_ms) {
		k_work_reschedule(&wifi_idle_work, K_MSEC(limit_ms - idle_ms));
		return;
	}

	LOG_WRN("Wi-Fi off after %d s idle%s", idle_ms / MSEC_PER_SEC,
		low ? " (low battery)" : "");
	wifi_idle_offs++;
	clip_post_event(CLIP_EVENT_WIFI_OFF);
}

#ifdef CONFIG_NRF70_SR_COEX
static void wifi_coex_configure(bool is_5ghz)
{
	bool sep = IS_ENABLED(CONFIG_COEX_SEP_ANTENNAS);
	bool ble = IS_ENABLED(CONFIG_SR_PROTOCOL_BLE);
	enum nrf_wifi_pta_wlan_op_band band = is_5ghz ?
		NRF_WIFI_PTA_WLAN_OP_BAND_5_GHZ : NRF_WIFI_PTA_WLAN_OP_BAND_2_4_GHZ;
	int ret;

	ret = nrf_wifi_coex_config_non_pta(sep, ble);
	if (ret)
	{
		LOG_WRN("Coex non-PTA config failed: %d", ret);
	}
	ret = nrf_wifi_coex_config_pta(band, sep, ble);
	if (ret)
	{
		LOG_WRN("Coex PTA config failed: %d", ret);
	}
	/* One-shot init detail; DBG keeps the debug FLASH budget in check
	 * (INF level compiles this out). */
	LOG_DBG("coex PTA (%s sep=%d ble=%d)", is_5ghz ? "5GHz" : "2.4GHz", sep, ble);
}
#endif

/* Format a device name as an RFC 1123 DHCP hostname label (ASCII alnum + '-'). */
static size_t sanitize_hostname(const char *src, char *dst, size_t dst_size)
{
	size_t pos = 0;

	if (!src || dst_size < 2) {
		return 0;
	}
	for (const unsigned char *p = (const unsigned char *)src;
	     *p && pos < dst_size - 1; p++) {
		if (isalnum(*p)) {
			dst[pos++] = (char)*p;
		} else if ((*p == '-' || *p == '_' || *p == ' ') &&
			   pos > 0 && dst[pos - 1] != '-') {
			dst[pos++] = '-';
		}
	}
	while (pos > 0 && dst[pos - 1] == '-') {
		pos--;
	}
	dst[pos] = '\0';
	return pos;
}

static void wifi_update_hostname(void)
{
#if defined(CONFIG_NET_HOSTNAME_DYNAMIC)
	char host[NET_HOSTNAME_MAX_LEN + 1];
	size_t len = sanitize_hostname(config_get_device_name(), host, sizeof(host));

	if (len == 0) {
		len = sanitize_hostname(ble_get_device_name(), host, sizeof(host));
	}
	if (len == 0) {
		len = sanitize_hostname("clip", host, sizeof(host));
	}
	if (len > 0) {
		(void)net_hostname_set(host, len);
	}
#endif
}

static void wifi_mgmt_event_handler(struct net_mgmt_event_callback *cb,
									uint64_t mgmt_event, struct net_if *iface)
{
	ARG_UNUSED(cb);
	ARG_UNUSED(iface);

	switch (mgmt_event)
	{
	case NET_EVENT_WIFI_SCAN_RESULT:
	{
		const struct wifi_scan_result *r =
			(const struct wifi_scan_result *)cb->info;
		const char *want = active_profile.ssid;

		if (r == NULL) {
			break;
		}
		if (scan_list_want) {
			scan_list_add(r);
		}
		if (!scan_probe_on) {
			break;
		}
		scan_probe_cnt++;
		if (r->rssi > scan_probe_best_rssi) {
			scan_probe_best_rssi = r->rssi;
		}
		if (want[0] != '\0' && r->ssid_length == strlen(want) &&
		    memcmp(r->ssid, want, r->ssid_length) == 0) {
			/* Keep the strongest BSS (2.4G and 5G may share the SSID). */
			if (!scan_probe_hit || r->rssi > scan_hit_rssi) {
				scan_probe_hit = true;
				scan_hit_rssi = r->rssi;
				scan_hit_band = r->band;
				scan_hit_ch = r->channel;
				scan_hit_sec = (uint8_t)r->security;
				scan_hit_mfp = (uint8_t)r->mfp;
			}
		}
		break;
	}
	case NET_EVENT_WIFI_SCAN_DONE:
	{
		const struct wifi_status *st = (const struct wifi_status *)cb->info;

		if (scan_probe_on) {
			scan_probe_status = st ? st->status : 0;
			scan_probe_done = true;
		}
		break;
	}
	default:
		break;
	}
}

/* STA-mode events (separate callback: different event mask, and the
 * info payload types differ from the AP ones). */
static void wifi_sta_event_handler(struct net_mgmt_event_callback *cb,
								   uint64_t mgmt_event, struct net_if *iface)
{
	ARG_UNUSED(cb);

	switch (mgmt_event) {
	case NET_EVENT_WIFI_CONNECT_RESULT:
	{
		const struct wifi_status *status = (const struct wifi_status *)cb->info;

		if (status && status->status == 0) {
			LOG_WRN("STA associated");
			sta_link_up = true;
		} else {
			sta_assoc_status = status ? status->status : -999;
			LOG_ERR("STA connect failed: %d", sta_assoc_status);
			sta_link_up = false;
		}
		sta_ev_conn++;
		sta_conn_ms = (int)(k_uptime_get() - sta_t_req);
		k_sem_give(&sta_connected_sem);
		break;
	}
	case NET_EVENT_WIFI_DISCONNECT_RESULT:
		LOG_WRN("STA disconnected");
		sta_ev_disc++;
		sta_link_up = false;
		k_sem_give(&sta_disconnected_sem);
		if (!lease_valid) {
			/* Our own teardown or a connect retry: nothing is up. */
			break;
		}
		/* Link loss is retryable. The transfer worker owns teardown and
		 * records LINK_LOST before advancing to the next saved profile. */
		wifi_note("sta:lost");
		lease_valid = false;
		lease_requested = false;
		cancel_wifi_timeout();
		break;
	default:
		break;
	}
}

static void wifi_sta_ipv4_event_handler(struct net_mgmt_event_callback *cb,
										uint64_t mgmt_event, struct net_if *iface)
{
	ARG_UNUSED(mgmt_event);

	{
		const struct in_addr *addr = (const struct in_addr *)cb->info;

		if (!lease_requested || !sta_link_up || !addr ||
		    iface != net_if_get_first_wifi()) {
			return;
		}
		if (net_ipv4_is_ll_addr(addr)) {
			return;   /* skip 169.254.x.x link-local */
		}
		/* Only a DHCP lease means "up". net_config also adds the
		 * static 192.168.4.1 to this interface (OVERRIDABLE, so that
		 * DHCP can take the one IPv4 slot), and that add fires this
		 * very event — taking it for a lease reported WiFi "on"
		 * with no address. */
		{
			struct net_if *addr_iface = iface;
			struct net_if_addr *ifaddr =
				net_if_ipv4_addr_lookup(addr, &addr_iface);

			if (!ifaddr || addr_iface != iface || ifaddr->addr_type != NET_ADDR_DHCP) {
				char ip[INET_ADDRSTRLEN];

				net_addr_ntop(AF_INET, addr, ip, sizeof(ip));
				LOG_WRN("STA IPv4 %s ignored (type %d, not a lease)",
					ip, ifaddr ? ifaddr->addr_type : -1);
				return;
			}
		}
		net_addr_ntop(AF_INET, addr, sta_ip, sizeof(sta_ip));
		LOG_WRN("STA IPv4: %s", sta_ip);
		sta_ev_addr++;
		lease_valid = true;   /* the "WiFi is up" flag the rest of the app reads */
		wifi_activity_touch();
		k_sem_give(&sta_addr_sem);
	}
}

static void wifi_ready_callback(bool ready)
{
	wifi_ready = ready;
	if (ready)
	{
		k_sem_give(&wifi_ready_sem);
	}
}

int wifi_init(void)
{
	struct net_if *iface;
	wifi_ready_callback_t cb;
	int ret;

	wifi_update_hostname();

	/* Register WiFi management events */
	net_mgmt_init_event_callback(&wifi_mgmt_cb, wifi_mgmt_event_handler,
								 WIFI_SCAN_MGMT_EVENTS);
	net_mgmt_add_event_callback(&wifi_mgmt_cb);

	net_mgmt_init_event_callback(&wifi_sta_mgmt_cb, wifi_sta_event_handler,
								 WIFI_STA_MGMT_EVENTS);
	net_mgmt_add_event_callback(&wifi_sta_mgmt_cb);
	net_mgmt_init_event_callback(&wifi_sta_ipv4_cb, wifi_sta_ipv4_event_handler,
								 WIFI_STA_IPV4_EVENTS);
	net_mgmt_add_event_callback(&wifi_sta_ipv4_cb);

	/* Register WiFi ready callback */
	iface = net_if_get_first_wifi();
	if (iface)
	{
		cb.wifi_ready_cb = wifi_ready_callback;
		ret = register_wifi_ready_callback(cb, iface);
		if (ret)
		{
			LOG_WRN("wifi_ready cb reg failed %d", ret);
		}
	}



	return 0;
}

static int wifi_set_reg_domain(struct net_if *iface)
{
	struct wifi_reg_domain regd = {0};
	int ret;

	regd.oper = WIFI_MGMT_SET;
	strncpy(regd.country_code, config_get_wifi_reg_domain(), WIFI_COUNTRY_CODE_LEN);

	ret = net_mgmt(NET_REQUEST_WIFI_REG_DOMAIN, iface, &regd, sizeof(regd));
	if (ret)
	{
		LOG_WRN("set reg domain: %d", ret);
	}

	return ret;
}

static int wifi_set_reg_domain(struct net_if *iface);
static int wifi_rpu_cold_boot(struct net_if *iface);
static void wifi_rpu_park_pins(void);

#define WIFI_AP_ENABLE_RETRIES 2

/* A missing ready event must not keep a phone request queued for the
 * entire boot timeout. Keep the full budget for a slow, healthy radio. */
static int wifi_wait_ready(void)
{
	for (int i = 0; i < 80; ++i) {
		if (transfer_cancelled()) {
			return -ECANCELED;
		}
		if (wifi_ready || !k_sem_take(&wifi_ready_sem, K_MSEC(100))) {
			return transfer_cancelled() ? -ECANCELED : 0;
		}
	}
	return -ETIMEDOUT;
}

/* Cold-boot the RPU: interface down, a settle delay, then back up and
 * wait for the ready callback. This is the only reliable way out of a
 * wedged RPU — the driver's own RPU_RECOVERY mechanism is unavailable
 * here (it depends on NRF_WIFI_LOW_POWER, which AP mode forces off),
 * so an AP_ENABLE sent to a stuck RPU just never answers.
 * Returns 0 when the interface is up and the RPU reported ready. */
static int wifi_rpu_cold_boot(struct net_if *iface)
{
	int64_t t0 = k_uptime_get();
	int ret;

	LOG_WRN("RPU cold boot (state suspect)");

	wifi_ready = false;
	k_sem_reset(&wifi_ready_sem);

	if (net_if_is_admin_up(iface)) {
		ret = net_if_down(iface);
		if (ret) {
			LOG_WRN("RPU cold boot: net_if_down %d", ret);
		}
	}

	/* Let the down propagate through the host stack and the RPU before
	 * powering it back up (mirrors the driver's own recovery delay). */
	k_sleep(K_MSEC(2000));
	if (transfer_cancelled()) {
		if (!net_if_is_admin_up(iface)) {
			wifi_rpu_park_pins();
		}
		return -ECANCELED;
	}

	ret = net_if_up(iface);
	if (ret) {
		LOG_ERR("RPU cold boot: net_if_up %d", ret);
		return ret;
	}

	ret = wifi_wait_ready();
	if (ret) {
		if (ret == -ETIMEDOUT) {
			LOG_ERR("RPU cold boot: ready timeout");
		}
		if (!net_if_down(iface)) {
			wifi_rpu_park_pins();
		}
		return ret;
	}

	rpu_state_suspect = false;
	LOG_WRN("RPU cold boot done in %d ms", (int)(k_uptime_get() - t0));
	return 0;
}

#define WIFI_STA_CONNECT_RETRIES 0 /* fail over in priority order in transfer.c */

/* 802.11 power save for the STA session. A station that never sleeps has
 * its receiver on continuously — every beacon and every slow broadcast
 * frame on the channel is received — and on 2.4 GHz that starved BLE
 * (17-29 of 30 AT commands lost on the bench, link drops). With PS the
 * station wakes for DTIM beacons only; after a TX it stays awake for
 * sta_ps_timeout_ms so request/response traffic and bulk downloads keep
 * flowing. 0 disables PS. */
static unsigned int sta_ps_timeout_ms = CONFIG_CLIP_STA_PS_TIMEOUT_MS;

static void wifi_sta_power_save(struct net_if *iface, bool enable)
{
	struct wifi_ps_params ps = {0};

	ps.enabled = enable ? WIFI_PS_ENABLED : WIFI_PS_DISABLED;
	ps.type = WIFI_PS_PARAM_STATE;
	if (net_mgmt(NET_REQUEST_WIFI_PS, iface, &ps, sizeof(ps)) != 0) {
		LOG_WRN("STA power save %s failed", enable ? "on" : "off");
		wifi_note("ps=%d fail", enable);
		return;
	}
	if (enable && sta_ps_timeout_ms > 0) {
		ps.type = WIFI_PS_PARAM_TIMEOUT;
		ps.timeout_ms = sta_ps_timeout_ms;
		if (net_mgmt(NET_REQUEST_WIFI_PS, iface, &ps, sizeof(ps)) != 0) {
			LOG_WRN("STA power save timeout %u failed", sta_ps_timeout_ms);
		}
	}
}

unsigned int wifi_sta_ps_config(unsigned int set_ms)
{
	if (set_ms != (unsigned int)-1) {
		sta_ps_timeout_ms = set_ms;
	}
	return sta_ps_timeout_ms;
}

#ifdef CONFIG_NRF70_SR_COEX
/* Coexistence for the STA path. The AP path configures the PTA right after
 * AP_ENABLE; the STA path never did, and an associated 2.4 GHz station then
 * starved BLE — on the bench every AT response took ~2 s and then the link
 * went silent. 2.4 GHz is assumed before scanning (the conservative side:
 * REQ is asserted for 5 GHz traffic too); once associated, follow the real
 * band so 5 GHz traffic stops contending. */
static void wifi_sta_coex_follow(struct net_if *iface)
{
	struct wifi_iface_status st = {0};
	bool is_5ghz = false;

	if (net_mgmt(NET_REQUEST_WIFI_IFACE_STATUS, iface, &st, sizeof(st)) == 0) {
		is_5ghz = (st.band == WIFI_FREQ_BAND_5_GHZ);
	}
	wifi_coex_configure(is_5ghz);
}
#endif

/* Per-attempt budgets. The result is ALSO checked against the supplicant
 * state, because the state is the ground truth: when a result event goes
 * missing the connection would otherwise sit completed and unused until the
 * wait expired, and the retry then tore down the association it had just
 * made. A fresh association takes up to ~20 s here (dual-band scan + auth +
 * 4-way handshake). */
#define WIFI_STA_ASSOC_TIMEOUT_S 45
#define WIFI_STA_DHCP_TIMEOUT_S  25

static bool wifi_supp_completed(struct net_if *iface)
{
	struct wifi_iface_status st = {0};

	return net_mgmt(NET_REQUEST_WIFI_IFACE_STATUS, iface, &st, sizeof(st)) == 0 &&
	       st.state == WIFI_STATE_COMPLETED;
}

/* Copy the interface's DHCP lease, if it has one, into ip[]. Same reason
 * as above: the lease event shares the association result's delivery path. */
static bool sta_lease_get(struct net_if *iface, char *ip, size_t len)
{
	struct net_if_ipv4 *ipv4 = iface->config.ip.ipv4;

	if (ipv4 == NULL) {
		return false;
	}
	for (int i = 0; i < NET_IF_MAX_IPV4_ADDR; i++) {
		struct net_if_addr *a = &ipv4->unicast[i].ipv4;

		if (!a->is_used || a->addr_type != NET_ADDR_DHCP ||
		    net_ipv4_is_ll_addr(&a->address.in_addr)) {
			continue;
		}
		net_addr_ntop(AF_INET, &a->address.in_addr, ip, len);
		return ip[0] != '\0';
	}
	return false;
}

static int wifi_sta_connect(struct net_if *iface)
{
	struct wifi_connect_req_params req;
	const char *ssid = active_profile.ssid;
	const char *psk = active_profile.password;
	int ret;

	sta_connect_calls++;

	if (!upload_profile_joinable(&active_profile)) {
		LOG_ERR("STA: no credentials");
		wifi_note("sta:no_creds");
		return -EINVAL;
	}

	memset(&req, 0, sizeof(req));
	req.ssid = (const uint8_t *)ssid;
	req.ssid_length = strlen(ssid);
	if (active_profile.open) {
		req.security = WIFI_SECURITY_TYPE_NONE;
		req.mfp = WIFI_MFP_DISABLE;
	} else {
		req.psk = (const uint8_t *)psk;
		req.psk_length = strlen(psk);
		req.security = WIFI_SECURITY_TYPE_PSK;
		req.mfp = WIFI_MFP_OPTIONAL;
	}
	req.channel = WIFI_CHANNEL_ANY;
	req.band = WIFI_FREQ_BAND_UNKNOWN;   /* let the router pick the band */

	for (int attempt = 0; attempt <= WIFI_STA_CONNECT_RETRIES; attempt++) {
		sta_assoc_status = 0;
		k_sem_reset(&sta_connected_sem);
		k_sem_reset(&sta_addr_sem);
		sta_link_up = false;
		sta_ip[0] = '\0';

		/* Let the supplicant report a timeout of its own (-ETIMEDOUT
		 * result) instead of scanning forever. */
		req.timeout = WIFI_STA_ASSOC_TIMEOUT_S;
		sta_t_req = k_uptime_get();

		ret = net_mgmt(NET_REQUEST_WIFI_CONNECT, iface, &req, sizeof(req));
		if (ret) {
			LOG_ERR("STA connect request failed: %d (try %d)", ret, attempt);
			wifi_note("sta:req=%d@%d", ret, attempt);
			continue;
		}

		bool assoc = false;
		int wait_rc = -EAGAIN;
		int64_t deadline = sta_t_req + WIFI_STA_ASSOC_TIMEOUT_S * MSEC_PER_SEC;

		while (k_uptime_get() < deadline) {
			if (transfer_cancelled()) {
				return -ECANCELED;
			}
			wait_rc = k_sem_take(&sta_connected_sem, K_MSEC(100));
			if (wait_rc == 0) {
				assoc = sta_link_up;
				break;
			}
			if (wifi_supp_completed(iface)) {
				assoc = true;
				sta_link_up = true;
				LOG_WRN("STA completed without a result event");
				break;
			}
		}
		if (assoc) {
			wifi_sta_coex_follow(iface);
		}
		if (!assoc) {
			if (wait_rc != 0) {
				LOG_WRN("STA connect timeout (try %d)", attempt);
				wifi_note("sta:no_result@%d,%dms ev=%u", attempt,
					  (int)(k_uptime_get() - sta_t_req), sta_ev_conn);
			} else {
				/* supplicant blacklists the SSID for 10 s after a
				 * failure; the next attempt inside that window
				 * cannot succeed. */
				wifi_note("sta:assoc=%d@%d,%dms ev=%u", sta_assoc_status,
					  attempt, sta_conn_ms, sta_ev_conn);
				if (sta_assoc_status == WIFI_STATUS_CONN_WRONG_PASSWORD) {
					return -EACCES;
				}
				if (sta_assoc_status == WIFI_STATUS_CONN_AP_NOT_FOUND) {
					return -ENOENT;
				}
			}
			continue;
		}

		/* Associated: ask the router for an address.
		 * The AP session leaves 192.168.4.1 (NET_ADDR_MANUAL) in the
		 * interface's ONLY IPv4 slot (NET_IF_UNICAST_IPV4_ADDR_COUNT=1;
		 * net_if_down() does not clear the address table), and
		 * net_if_ipv4_addr_add() only lets DHCP override an
		 * OVERRIDABLE address. Without removing it the ACK's add
		 * returns NULL, the client parks in REQUESTING and no
		 * NET_EVENT_IPV4_ADDR_ADD ever arrives. */
		{
			struct in_addr ap_addr;

			if (net_addr_pton(AF_INET, CONFIG_NET_CONFIG_MY_IPV4_ADDR,
					  &ap_addr) == 0) {
				struct net_if_addr *ifaddr =
					net_if_ipv4_addr_lookup(&ap_addr, &iface);

				if (ifaddr) {
					net_if_ipv4_addr_rm(iface, &ap_addr);
					LOG_WRN("STA: released AP addr %s for DHCP",
						CONFIG_NET_CONFIG_MY_IPV4_ADDR);
				}
			}
			/* A previous STA session's lease also squats the slot,
			 * and net_dhcpv4_start() is a no-op while BOUND. */
			net_dhcpv4_stop(iface);
		}
		wifi_update_hostname();
		lease_requested = true;
		net_dhcpv4_start(iface);
		bool leased = false;

		for (int i = 0; i < WIFI_STA_DHCP_TIMEOUT_S * 10 && !leased; i++) {
			if (transfer_cancelled()) {
				return -ECANCELED;
			}
			if (!sta_link_up) {
				return -ENETDOWN;
			}
			leased = k_sem_take(&sta_addr_sem, K_MSEC(100)) == 0 && sta_ip[0] != '\0';
			if (!leased && sta_lease_get(iface, sta_ip, sizeof(sta_ip))) {
				leased = true;
				lease_valid = true;   /* same bookkeeping as the event */
				wifi_activity_touch();
				LOG_WRN("STA lease %s without a lease event", sta_ip);
			}
		}
		if (!leased) {
			LOG_WRN("STA DHCP timeout");
			wifi_note("sta:dhcp_to@%d ev=%u/%u/%u", attempt, sta_ev_conn,
				  sta_ev_disc, sta_ev_addr);
			net_mgmt(NET_REQUEST_WIFI_DISCONNECT, iface, NULL, 0);
			sta_link_up = false;
			return -EADDRNOTAVAIL;
		}
		/* Session is up: let the radio sleep between beacons (see
		 * wifi_sta_power_save). Re-applied after a transfer ends. */
		wifi_sta_power_save(iface, true);

		wifi_note("ok sta %s@%dms ev=%u", sta_ip,
			  (int)(k_uptime_get() - sta_t_req), sta_ev_conn);
		return 0;
	}
	return -ETIMEDOUT;
}

static int wifi_sta_disconnect(struct net_if *iface)
{
	if (!sta_link_up) {
		return 0;
	}
	k_sem_reset(&sta_disconnected_sem);
	net_mgmt(NET_REQUEST_WIFI_DISCONNECT, iface, NULL, 0);
	if (k_sem_take(&sta_disconnected_sem, K_SECONDS(5))) {
		LOG_WRN("STA disconnect timeout");
	}
	sta_link_up = false;
	sta_ip[0] = '\0';
	return 0;
}

/* net_if_down + pin park; the only way the RPU is ever powered down. */
static void wifi_power_down_iface(struct net_if *iface)
{
	wifi_ready = false;
	k_sem_reset(&wifi_ready_sem);
	if (net_if_is_admin_up(iface)) {
		int rc = net_if_down(iface);

		if (rc) {
			LOG_WRN("net_if_down failed: %d", rc);
		} else {
			wifi_rpu_park_pins();
		}
	}
}

void wifi_call_stats(uint16_t *on, uint16_t *off, uint16_t *conn)
{
	*on = wifi_on_calls;
	*off = wifi_off_calls;
	*conn = sta_connect_calls;
}


/* Drive the nRF7002 BUCKEN and IOVDD control pins low again. After
 * net_if_down() the bus driver leaves both pins DISCONNECTED (high-Z) —
 * its own early-init comment warns that a floating BUCKEN "could
 * accidentally power the module". Parking them low gives a defined
 * off-state (regulator really off, IO pins not half-driven) until the next
 * bring-up, which reconfigures them anyway. */
static void wifi_rpu_park_pins(void)
{
	int ret = nrf_wifi_gpio_config_early();

	if (ret) {
		LOG_WRN("RPU pin park failed: %d", ret);
	}
}

/* net_if_up + wait for the driver's ready callback. RPU cold start (QSPI
 * firmware download, patching, calibration) regularly exceeds 3 s,
 * especially on a 5 GHz channel — the old 3 s budget made first-time
 * bring-up a coin flip. Leaves rpu_state_suspect set when the RPU never
 * reported ready. */
static int wifi_iface_up(struct net_if *iface)
{
	int ret;

	ret = net_if_up(iface);
	if (ret)
	{
		LOG_ERR("net_if_up failed: %d", ret);
		wifi_note("if_up=%d", ret);
		return ret;
	}

	ret = wifi_wait_ready();
	if (ret) {
		if (ret == -ETIMEDOUT) {
			LOG_ERR("WiFi ready timeout");
			wifi_note("ready_to");
			rpu_state_suspect = true;
		}
		if (!net_if_down(iface)) {
			wifi_rpu_park_pins();
		}
		return ret;
	}
	return 0;
}

static int wifi_on(void)
{
	struct net_if *iface;
	int ret;

	wifi_on_calls++;

	lease_requested = false;
	lease_valid = false;
	sta_link_up = false;
	sta_ip[0] = '\0';

	iface = net_if_get_first_wifi();
	if (!iface)
	{
		LOG_ERR("No WiFi interface");
		wifi_note("no_iface");
		return -ENODEV;
	}

	int64_t t_start = k_uptime_get();

	/* WiFi bring-up holds the radio for seconds. Relax the BLE link
	 * parameters for the duration so coexistence doesn't supervise the
	 * connection out (restored below, on both the success and the
	 * failure path). */
	ble_set_wifi_busy(true);

	/* A previous request never answered: the RPU is in an unknown state.
	 * Cold-boot it first — sending AP_ENABLE to a wedged RPU produces no
	 * result event at all, which is exactly the failure this guards. */
	if (rpu_state_suspect)
	{
		ret = wifi_rpu_cold_boot(iface);
		if (ret)
		{
			LOG_ERR("wifi_on: RPU cold boot failed %d", ret);
			wifi_note("rpu_boot=%d", ret);
			lease_valid = false;
			ble_set_wifi_busy(false);
			return ret;
		}
	}
	/* Bring up interface if not already up */
	else if (!net_if_is_admin_up(iface))
	{
		ret = wifi_iface_up(iface);
		if (ret && (ret == -ECANCELED || transfer_cancelled())) {
			ble_set_wifi_busy(false);
			return -ECANCELED;
		}
		if (ret)
		{
			/* The RPU's first power-on after a long idle can miss the
			 * bus driver's fixed handshake windows (a single RDSR2
			 * read, a 10 ms RDSR1 poll) while its rails and clock are
			 * still settling cold. One full cold boot — down, 2 s,
			 * up — is the retry that works; giving up here is what
			 * made "AP on after sleep" look flaky. */
			LOG_WRN("RPU did not come up (%d), retrying with a cold boot", ret);
			wifi_note("cold_retry %d", ret);
			rpu_state_suspect = true;
			ret = wifi_rpu_cold_boot(iface);
			if (ret)
			{
				wifi_note("rpu_boot=%d", ret);
				lease_valid = false;
				ble_set_wifi_busy(false);
				return ret;
			}
		}
	}

	LOG_WRN("wifi_on: iface ready in %d ms (rpu_suspect=%d)",
		(int)(k_uptime_get() - t_start), rpu_state_suspect);

	/* Set regulatory domain */
	wifi_set_reg_domain(iface);

#ifdef CONFIG_NRF70_SR_COEX
	wifi_coex_configure(false);
#endif
	ret = wifi_sta_connect(iface);
	if (ret) {
		LOG_WRN("wifi_on: STA failed, cleaning up (%s)", wifi_last_err);
		lease_requested = false;
		lease_valid = false;
		net_dhcpv4_stop(iface);
		(void)net_mgmt(NET_REQUEST_WIFI_DISCONNECT, iface, NULL, 0);
		wifi_power_down_iface(iface);
		ble_set_wifi_busy(false);
		return ret;
	}
	/* The idle count (wifi_activity_touch) starts with the session. */
	wifi_activity_touch();

	/* The BLE link keeps its relaxed cadence for as long as Wi-Fi is up
	 * (wifi_off() restores it, radio quiet). Putting it back here, right
	 * as the AP starts, was one of the two moments the link died on the
	 * bench. */

	ble_notify_event("wifi", "on");
	display_notify_wifi(true);

	return 0;
}

static int wifi_off(void)
{
	struct net_if *iface = net_if_get_first_wifi();
	struct in_addr lease;
	bool had_lease = sta_ip[0] && net_addr_pton(AF_INET, sta_ip, &lease) == 0;

	wifi_off_calls++;
	cancel_wifi_timeout();
	lease_requested = false;
	lease_valid = false;
	if (iface) {
		if (net_if_is_admin_up(iface)) {
			wifi_sta_disconnect(iface);
		}
		net_dhcpv4_stop(iface);
		if (had_lease) {
			net_if_ipv4_addr_rm(iface, &lease);
		}
		wifi_power_down_iface(iface);
	}
	sta_ip[0] = '\0';
	sta_link_up = false;
	ble_set_wifi_busy(false);
	ble_notify_event("wifi", "off");
	display_notify_wifi(false);
	return iface ? 0 : -ENODEV;
}

bool wifi_is_interface_up(void)
{
	struct net_if *iface = net_if_get_first_wifi();

	if (!iface)
	{
		return false;
	}
	return net_if_is_up(iface);
}

/* ========================================================================== */
/* WiFi worker thread                                                          */
/* ========================================================================== */

/*
 * wifi_on()/wifi_off() block for seconds (nRF70 RPU boot, AP-enable round
 * trips, up to 3 x 5 s enable retries, AP-disable wait). They used to run on
 * the main event thread — for the whole bring-up the dispatcher processed
 * nothing: button events queued unseen and no UI events were posted (the
 * "WiFi turning on, buttons and UI frozen" window). The dispatcher now only
 * queues a request here (wifi_request_async) and commits the state
 * transition immediately; the blocking work runs on this thread. AT+WIFI
 * keeps its old response timing (ok:true => AP actually up) by blocking on
 * wifi_wait_ops_done() from the AT server thread only.
 */
struct wifi_req {
	uint8_t on;
};

K_MSGQ_DEFINE(wifi_req_q, sizeof(struct wifi_req), 4, 2);

static K_MUTEX_DEFINE(wifi_op_mu);
static K_CONDVAR_DEFINE(wifi_op_cv);
/* True from request enqueue until the worker finishes the last queued op. */
static bool wifi_op_busy;
static int wifi_op_rc;
/* ON requests enqueued-but-not-yet-executed. The dispatcher's WIFI_OFF
 * handler uses this to drop a stale failure-revert OFF that would tear
 * down a newer bring-up (and to see through the lease_valid window while
 * an ON is mid-flight). */
static atomic_t wifi_on_pending_ct = ATOMIC_INIT(0);

static void wifi_worker_fn(void *p1, void *p2, void *p3)
{
	struct wifi_req req;

	ARG_UNUSED(p1);
	ARG_UNUSED(p2);
	ARG_UNUSED(p3);

	while (true) {
		k_msgq_get(&wifi_req_q, &req, K_FOREVER);

		int rc = req.on ? wifi_on() : wifi_off();
		if (req.on) {
			atomic_dec(&wifi_on_pending_ct);
		}

		k_mutex_lock(&wifi_op_mu, K_FOREVER);
		wifi_op_rc = rc;
		if (k_msgq_num_used_get(&wifi_req_q) == 0) {
			wifi_op_busy = false;
		}
		k_condvar_broadcast(&wifi_op_cv);
		k_mutex_unlock(&wifi_op_mu);

		if (rc != 0) {
			LOG_WRN("WiFi %s failed: %d", req.on ? "on" : "off", rc);
		}

		/* The transfer worker always waits for the result and dispatches
		 * OFF synchronously, even after a failed join. */
	}
}

/* Runs the net bring-up path (net_mgmt, DHCP server, coex config, a router
 * join) that previously lived on the 6K main stack alongside much more.
 * 6144: joined to a router the thread reached 4072 of its 4096 bytes on
 * the bench (2026-12-11) -- 24 bytes from the stack guard. The 2 KB came
 * from the AT server thread (CLIP_AT_SERVER_STACK_SIZE). */
K_THREAD_DEFINE(wifi_worker_thread, 6144,
		wifi_worker_fn, NULL, NULL, NULL,
		5, 0, 0);

int wifi_request_async(bool on)
{
	struct wifi_req req = { .on = on };
	int ret;

	/* Publish the enqueue and busy flag as one operation. Otherwise
	 * an earlier worker completion can incorrectly clear a new request. */
	k_mutex_lock(&wifi_op_mu, K_FOREVER);
	if (on) {
		atomic_inc(&wifi_on_pending_ct);
	}
	ret = k_msgq_put(&wifi_req_q, &req, K_NO_WAIT);
	if (!ret) {
		wifi_op_busy = true;
	} else if (on) {
		atomic_dec(&wifi_on_pending_ct);
	}
	k_mutex_unlock(&wifi_op_mu);

	return ret;
}

bool wifi_on_pending(void)
{
	return atomic_get(&wifi_on_pending_ct) > 0;
}

/* Supplicant state of the WiFi interface, for AT+WIFI? ("supp"). The
 * state is wpa_s->wpa_state (1:1): a connect that never answers leaves
 * the supplicant in SCANNING (no suitable BSS) or in a handshake state. */
const char *wifi_supp_state_name(void)
{
	static const char *const names[] = {
		"DISCONNECTED", "IFACE_DISABLED", "INACTIVE", "SCANNING",
		"AUTHENTICATING", "ASSOCIATING", "ASSOCIATED", "4WAY",
		"GROUP", "COMPLETED",
	};
	struct net_if *iface = net_if_get_first_wifi();
	struct wifi_iface_status st = {0};

	if (!iface ||
	    net_mgmt(NET_REQUEST_WIFI_IFACE_STATUS, iface, &st, sizeof(st)) != 0) {
		return "none";
	}
	if (st.state < 0 || st.state > WIFI_STATE_COMPLETED) {
		return "?";
	}
	return names[st.state];
}

struct wifi_link_sample wifi_current_link(void)
{
	struct net_if *iface = net_if_get_first_wifi();
	struct wifi_iface_status st = {0};
	struct wifi_link_sample sample = {0};

	if (iface && lease_valid &&
	    !net_mgmt(NET_REQUEST_WIFI_IFACE_STATUS, iface, &st, sizeof(st)) &&
	    st.state == WIFI_STATE_COMPLETED) {
		if (st.band == WIFI_FREQ_BAND_5_GHZ) {
			sample.band_mhz = 5000;
		} else if (st.band == WIFI_FREQ_BAND_2_4_GHZ) {
			sample.band_mhz = 2400;
		}
		if (st.channel > 0 && st.channel < 255) {
			sample.channel = st.channel;
		}
		if (st.rssi >= -127 && st.rssi < 0) {
			sample.rssi = st.rssi;
		}
	}
	return sample;
}

/* Free bytes and high-water mark of the largest static heap (the system
 * heap the supplicant allocates from). */
void wifi_sta_event_stats(uint16_t *conn, uint16_t *disc, uint16_t *addr, int *conn_ms)
{
	*conn = sta_ev_conn;
	*disc = sta_ev_disc;
	*addr = sta_ev_addr;
	*conn_ms = sta_conn_ms;
}

void wifi_heap_stats(size_t *free_bytes, size_t *max_used)
{
	struct k_heap *heaps = NULL;
	int n = k_heap_array_get(&heaps);
	size_t biggest = 0;

	*free_bytes = 0;
	*max_used = 0;
	for (int i = 0; i < n; i++) {
		struct sys_memory_stats st;

		if (heaps[i].heap.init_bytes <= biggest ||
		    sys_heap_runtime_stats_get(&heaps[i].heap, &st) != 0) {
			continue;
		}
		biggest = heaps[i].heap.init_bytes;
		*free_bytes = st.free_bytes;
		*max_used = st.max_allocated_bytes;
	}
}

/* Active scan on the WiFi interface (AT+WSCAN): brings the RPU up
 * like wifi_on() does, scans both bands and reports how many BSSes the
 * driver delivered and whether the configured STA SSID is among them.
 * The RPU is powered down again if this call brought it up. Runs on the
 * caller's thread (AT server); returns 0 when the scan completed and
 * -EBUSY, out[] saying so, while the Wi-Fi is up. */
int wifi_scan_probe(char *out, size_t out_len)
{
	struct net_if *iface = net_if_get_first_wifi();
	struct wifi_scan_params params = {0};
	int64_t t0 = k_uptime_get();
	bool was_up;
	int ret = 0;

	out[0] = '\0';
	if (!iface) {
		return -ENODEV;
	}
	was_up = net_if_is_admin_up(iface);
	if (lease_valid || was_up) {
		/* Only with the Wi-Fi off: a scan on a running session would end
		 * with the BLE timing that session runs on reset (below). */
		snprintf(out, out_len, "busy: WiFi is running");
		return -EBUSY;
	}
	ble_set_wifi_busy(true);
	if (!was_up) {
		if (rpu_state_suspect) {
			ret = wifi_rpu_cold_boot(iface);
		} else {
			ret = net_if_up(iface);
			if (ret == 0) {
				ret = wifi_wait_ready();
				if (ret == -ETIMEDOUT) {
					rpu_state_suspect = true;
				}
			}
		}
		if (ret != 0) {
			snprintf(out, out_len, "ifup=%d", ret);
			goto out;
		}
	}
	wifi_set_reg_domain(iface);

	scan_probe_on = true;
	scan_probe_done = false;
	scan_probe_hit = false;
	scan_probe_cnt = 0;
	scan_probe_best_rssi = -128;
	scan_probe_status = -1;
	params.scan_type = WIFI_SCAN_TYPE_ACTIVE;
	params.bands = BIT(WIFI_FREQ_BAND_2_4_GHZ) | BIT(WIFI_FREQ_BAND_5_GHZ);
	ret = net_mgmt(NET_REQUEST_WIFI_SCAN, iface, &params, sizeof(params));
	if (ret != 0) {
		scan_probe_on = false;
		snprintf(out, out_len, "req=%d", ret);
		goto out;
	}
	/* A full dual-band active scan takes ~2-4 s; 20 s is ample. */
	for (int i = 0; i < 200 && !scan_probe_done; i++) {
		if (transfer_cancelled()) {
			scan_probe_on = false;
			snprintf(out, out_len, "cancelled");
			ret = -ECANCELED;
			goto out;
		}
		k_sleep(K_MSEC(100));
	}
	scan_probe_on = false;
	snprintf(out, out_len,
		 "%s n=%u best=%d st=%d | %s rssi=%d band=%u ch=%u sec=%u mfp=%u | %dms",
		 scan_probe_done ? "done" : "timeout", (unsigned)scan_probe_cnt,
		 (int)scan_probe_best_rssi, scan_probe_status,
		 scan_probe_hit ? "match" : "-",
		 (int)scan_hit_rssi, (unsigned)scan_hit_band,
		 (unsigned)scan_hit_ch, (unsigned)scan_hit_sec,
		 (unsigned)scan_hit_mfp, (int)(k_uptime_get() - t0));
	ret = !scan_probe_done ? -ETIMEDOUT : (scan_probe_status ? -EIO : 0);
out:
	if (!was_up) {
		/* The RPU draws ~30 mA while it is up: leave it off. */
		wifi_ready = false;
		k_sem_reset(&wifi_ready_sem);
		if (net_if_is_admin_up(iface)) {
			net_if_down(iface);
			wifi_rpu_park_pins();
		}
	}
	ble_set_wifi_busy(false);
	return ret;
}

int wifi_scan_networks(char *out, size_t out_len)
{
	struct net_if *iface = net_if_get_first_wifi();
	int ret;

	/* The scan runs only with the Wi-Fi off (wifi_scan_probe). One that is
	 * refused leaves the list of the last scan as it was. */
	if (!lease_valid && (iface == NULL || !net_if_is_admin_up(iface))) {
		scan_net_count = 0;
	}
	scan_list_want = true;
	ret = wifi_scan_probe(out, out_len);
	scan_list_want = false;
	if (ret == 0) {
		scan_list_at = k_uptime_get();
	}
	return ret;
}

int wifi_scan_network_count(void)
{
	return scan_net_count;
}

const char *wifi_band_name(uint8_t band)
{
	switch (band) {
	case WIFI_FREQ_BAND_5_GHZ:
		return "5";
	case WIFI_FREQ_BAND_6_GHZ:
		return "6";
	default:
		return "2.4";
	}
}

const char *wifi_sec_name(uint8_t security, uint8_t mfp)
{
	switch (security) {
	case WIFI_SECURITY_TYPE_NONE:
		return "open";
	/* Only WPA2-capable networks can be saved as profiles. */
	case WIFI_SECURITY_TYPE_PSK:
	case WIFI_SECURITY_TYPE_PSK_SHA256:
		return "wpa2";
	case WIFI_SECURITY_TYPE_SAE:
	case WIFI_SECURITY_TYPE_SAE_H2E:
	case WIFI_SECURITY_TYPE_SAE_AUTO:
		/* A WPA2/WPA3 network is reported here as well, with frame
		 * protection only capable: the station joins it as WPA2. Required
		 * means WPA3-only, for which this build has no SAE. */
		return mfp == WIFI_MFP_REQUIRED ? "wpa3" : "wpa2";
	case WIFI_SECURITY_TYPE_WPA_PSK:
		return "wpa";
	case WIFI_SECURITY_TYPE_WEP:
		return "wep";
	case WIFI_SECURITY_TYPE_EAP:
		return "enterprise";
	default:
		return "other";
	}
}

const struct wifi_scan_net *wifi_scan_network(int index)
{
	return index < scan_net_count ? &scan_nets[index] : NULL;
}

int wifi_scan_age_s(void)
{
	return scan_list_at < 0 ? -1 : (int)((k_uptime_get() - scan_list_at) / MSEC_PER_SEC);
}

int wifi_wait_ops_done(k_timeout_t timeout)
{
	int rc;

	k_mutex_lock(&wifi_op_mu, K_FOREVER);
	rc = wifi_op_rc;
	while (wifi_op_busy || k_msgq_num_used_get(&wifi_req_q) > 0) {
		if (k_condvar_wait(&wifi_op_cv, &wifi_op_mu, timeout) != 0) {
			rc = -EAGAIN;
			break;
		}
		rc = wifi_op_rc;
	}
	k_mutex_unlock(&wifi_op_mu);

	return rc;
}

bool wifi_ops_busy(void)
{
	bool busy;

	k_mutex_lock(&wifi_op_mu, K_FOREVER);
	busy = wifi_op_busy || k_msgq_num_used_get(&wifi_req_q) > 0;
	k_mutex_unlock(&wifi_op_mu);
	return busy;
}

bool wifi_ap_is_running(void)
{
	return lease_valid;
}

const char *wifi_get_ip_address(void)
{
	return wifi_is_sta_connected() ? sta_ip : "0.0.0.0";
}

bool wifi_is_sta_mode(void)
{
	return true;
}

bool wifi_is_sta_connected(void)
{
	return sta_link_up && lease_valid && sta_ip[0] != '\0';
}
