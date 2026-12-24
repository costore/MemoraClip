/*
 * Copyright (c) 2025 Seeed Technology Co., Ltd.
 *
 * SPDX-License-Identifier: Apache-2.0
 */

#ifndef CLIP_WIFI_H
#define CLIP_WIFI_H

#include <stdbool.h>
#include <zephyr/kernel.h>   /* k_timeout_t for wifi_wait_ops_done */
#include <stdint.h>

/* Wi-Fi STA for scans and device-initiated DTLS sessions only. */
int wifi_init(void);
struct upload_profile;
void wifi_select_profile(const struct upload_profile *profile);

/* Join or tear down one profile asynchronously. */
int wifi_request_async(bool on);

/* Wait for the Wi-Fi worker and return its result. */
int wifi_wait_ops_done(k_timeout_t timeout);

bool wifi_on_pending(void);

/* True while the WiFi worker is running or has queued on/off requests. */
bool wifi_ops_busy(void);

/**
 * @brief Check if WiFi interface is up
 *
 * @return true if interface is up (radio powered on), false otherwise
 */
bool wifi_is_interface_up(void);

/* Legacy display/battery indicator, now reflects a STA lease. */
bool wifi_ap_is_running(void);

/* The Wi-Fi closes itself CONFIG_CLIP_WIFI_IDLE_TIMEOUT_S after the last
 * thing that used it (on battery; see wifi.c). Anything that uses it calls
 * wifi_activity_touch(): every datagram received over UDP, every frame sent
 * in a transfer, a client joining or leaving. Cheap enough per frame. */
void wifi_activity_touch(void);

/* How many times the Wi-Fi was switched off for idling (AT+WSTA=diag). */
uint16_t wifi_idle_off_count(void);

/* Called by the battery poll: below the Wi-Fi battery floor an open session
 * is looked at again at once instead of at the end of the idle period. */
void wifi_battery_changed(void);

const char *wifi_get_ip_address(void);

/* Last STA/AP bring-up outcome for AT+WIFI? ("last_error"), e.g.
 * "ok sta 192.168.4.99@9100ms", "sta:assoc=-110@1,20300ms", "sta:dhcp_to@0".
 * Empty before the first bring-up. */
const char *wifi_get_last_error(void);

/* Supplicant state of the WiFi interface ("SCANNING", "ASSOCIATING", ...,
 * "none" when the interface is not registered with the supplicant). */
const char *wifi_supp_state_name(void);

/* STA event counters seen by the mgmt handler (connect results, disconnect
 * results, DHCP leases) and the request->CONNECT_RESULT time in ms. */
/* Read a live association once after DHCP. Zero means unavailable. */
struct wifi_link_sample {
	uint16_t band_mhz;
	uint8_t channel;
	int8_t rssi;
};
struct wifi_link_sample wifi_current_link(void);
void wifi_sta_event_stats(uint16_t *conn, uint16_t *disc, uint16_t *addr, int *conn_ms);

/* How many times wifi_on()/wifi_off()/wifi_sta_connect() ran (diag). */
void wifi_call_stats(uint16_t *on, uint16_t *off, uint16_t *conn);

/* What ended the previous run of this power cycle: "fatal <n>" (Zephyr's
 * reason) for a recorded fatal error, "wdt: main loop stalled" for the
 * watchdog, "" otherwise. See fault_record.c. */
const char *fault_record_get(void);

/* NRF_RESET->RESETREAS of the current boot: why the previous run ended
 * (bit 0 pin reset, 1 watchdog, 2 debugger, 3 software request, 4 lock-up,
 * 5 woken from off; 0 after a power cycle). */
uint32_t fault_record_resetreas(void);

/* Call once at the very start of main(): captures RESETREAS and reads the
 * code the previous run left (fault_record_get()). */
void fault_record_boot(void);

/* The hardware watchdog says here why it stopped feeding: the next boot
 * answers it in fault_record_get(). A register write, ISR-safe. */
void fault_record_wdt_stall(void);

/* STA power save "stay awake after TX" time in ms (0 = PS off). Pass
 * (unsigned)-1 to only read. AT+WSTA=ps<ms> sets it and reconnects. */
unsigned int wifi_sta_ps_config(unsigned int set_ms);

/* Free bytes / high-water mark of the system heap (the supplicant's). */
void wifi_heap_stats(size_t *free_bytes, size_t *max_used);

/* Active dual-band scan; fills out[] with a compact result and returns 0
 * when the scan completed. -EBUSY while WiFi is up. Blocks up to ~30 s. */
int wifi_scan_probe(char *out, size_t out_len);

/* One network of the list AT+WSCAN reads: its strongest BSS. A network that
 * broadcasts on both bands is one entry, the stronger BSS. */
struct wifi_scan_net {
	char ssid[33];         /* NUL-terminated */
	int8_t rssi;
	uint8_t band;          /* enum wifi_frequency_band */
	uint8_t channel;
	uint8_t security;      /* enum wifi_security_type */
	uint8_t mfp;           /* enum wifi_mfp_options */
};

/* Scan both bands for AT+WSCAN and fill the list the pages are read from:
 * the strongest networks, one entry per SSID, strongest first. Returns 0
 * when the scan completed; out[] says why not otherwise (-EBUSY: WiFi is
 * up). The radio is powered down again if this call brought it up. */
int wifi_scan_networks(char *out, size_t out_len);

int wifi_scan_network_count(void);
const struct wifi_scan_net *wifi_scan_network(int index);

/* "2.4", "5" or "6" for the band of a BSS. */
const char *wifi_band_name(uint8_t band);
/* "open", "wpa2" (what AT+WSTA joins with a password), "wpa3", "wpa",
 * "wep", "enterprise" or "other". */
const char *wifi_sec_name(uint8_t security, uint8_t mfp);

/* Seconds since the scan that filled the list; -1 when there was none. */
int wifi_scan_age_s(void);

bool wifi_is_sta_mode(void);
/* Association and a valid DHCP lease are both required. */
bool wifi_is_sta_connected(void);

#endif /* CLIP_WIFI_H */
