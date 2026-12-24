/* SPDX-License-Identifier: Apache-2.0 */
/* Real upload worker under a deterministic radio/scheduler. Synthetic sessions
 * only. Public integration tests use an ephemeral feed* identity over stdin. */
#include "at_server.h"
#include "audio.h"
#include "battery.h"
#include "ble.h"
#include "clip_event.h"
#include "config.h"
#include "display.h"
#include "storage.h"
#include "transfer.h"
#include "transport.h"
#include "upload_service.h"
#include "usb_cdc.h"
#include "wifi.h"
#ifndef QUEUE_TEST_110
#include "upload_relay.h"
#include <poll.h>
#include <unistd.h>
#endif
#include <errno.h>
#include <mbedtls/platform_util.h>
#include <psa/crypto.h>
#include <setjmp.h>
#include <stdarg.h>
#include <stdio.h>
#include <string.h>
#include <time.h>
#include <zephyr/sys/byteorder.h>
#include <zephyr/random/random.h>
#include <hal/nrf_ficr.h>

#define MANUAL "20261221000001"
#define AUTO "20261221000002"
#define BYTES (12800 * 82)
static struct k_work_delayable *retry;
#ifdef QUEUE_TEST_110
#define COMMAND_COUNT 5
#define FIRST_JOB_AUTO false
#else
#define COMMAND_COUNT 6
#define FIRST_JOB_AUTO true
#endif
static const struct at_command *commands[COMMAND_COUNT];
static int count, attempts, starts, holds;
static uint32_t epoch = 1;
static uint8_t id[8];
static char notice[7], response[1280];
static bool allowed = true, connected, recording, ota, mounted = true;
static enum clip_state state = CLIP_STATE_IDLE;
static unsigned profile;
static int64_t advance;
static bool run_cancelled_worker;
static bool checked_active_upload;
static void worker(enum upload_reason reason);
static void command(const char *name, int type, const char *args, const char *expected);
static int join_result[5];
static jmp_buf idle;
static const char *mode;
#ifdef UPLOAD_LIVE
static void deliver_live_frames(void);
#endif
const char *fault = "";
void run_upload_task(void);

#ifndef QUEUE_TEST_110
/* Test-only ATT link. The other endpoint runs the same Dart packet relay
 * as the app. No UDP socket or server secret is available to this adapter. */
static int phone_fd = -1;
static size_t forwarded;
static unsigned offer_requests;
static void from_phone(int timeout_ms)
{
	struct pollfd fd = {.fd = phone_fd, .events = POLLIN};
	uint8_t fragment[180], n;
	if (poll(&fd, 1, timeout_ms) <= 0) {
		return;
	}
	assert(read(phone_fd, &n, 1) == 1 && n && n <= sizeof(fragment));
	size_t offset = 0;
	while (offset < n) {
		ssize_t part = read(phone_fd, fragment + offset, n - offset);
		assert(part > 0);
		offset += part;
	}
	int rc = upload_relay_input(fragment, n, epoch);
	assert(rc >= 0);
	if (rc == 1) {
		transfer_relay_available();
	}
}

uint16_t ble_relay_mtu(void) { return 185; }
int ble_relay_notify(const uint8_t *packet, size_t n, uint32_t link)
{
	assert(n && n <= 180 && epoch && link == epoch && phone_fd >= 0);
	assert(strcmp(mode, "relay-wifi") && !connected);
	uint8_t size = n;
	assert(write(phone_fd, &size, 1) == 1 && write(phone_fd, packet, n) == (ssize_t)n);
	forwarded += n;
	if (n == 1 && packet[0] == 0xa7) {
		offer_requests++;
		assert(!strcmp(mode, "relay-empty-stream") && offer_requests == 1);
		from_phone(5000);
	}
	if (!strcmp(mode, "relay-preempt") && !checked_active_upload && forwarded >= 95000) {
		command("UP", AT_CMD_TYPE_READ, NULL, "\"relaying\":true");
		checked_active_upload = true;
		transfer_preempt_for_recording();
	}
	if (!strcmp(mode, "relay-cut") && forwarded >= 150000) {
		epoch = 0;
	}
	return 0;
}
#endif

int sys_csrand_get(void *p, size_t n)
{
	return psa_generate_random(p, n) == PSA_SUCCESS ? 0 : -EIO;
}

const char *config_get_wifi_sta_ssid(void) { return ""; }
const char *config_get_wifi_sta_psk(void) { return ""; }
void config_retire_wifi_sta_creds(void) {}
uint32_t nrf_ficr_deviceid_get(void *dev, int idx) { return sys_get_be32(id + (idx ? 0 : 4)); }
bool clip_event_ota_in_progress(void) { return ota; }
bool audio_is_recording(void) { return recording; }
bool audio_start_pending(void) { return false; }
bool usb_cdc_is_enabled(void) { return false; }
bool clip_data_reset_pending(void) { return false; }
bool wifi_ops_busy(void) { return false; }
bool wifi_ap_is_running(void) { return connected; }
#ifndef QUEUE_TEST_110
struct wifi_link_sample wifi_current_link(void)
{
	assert(connected);
	return (struct wifi_link_sample){ .band_mhz = 5000, .channel = 36, .rssi = -63 };
}
#endif
bool wifi_is_sta_connected(void) { return connected; }
bool battery_wifi_allowed(void) { return allowed; }
enum clip_state clip_event_get_state(void) { return state; }
uint32_t ble_control_epoch(void) { return epoch; }
int clip_event_ota_authorize(uint32_t link, const char *answer) { return -EPERM; }

int64_t k_uptime_get(void)
{
	/* Offline cases advance time explicitly. CPU load on the build host
	 * must not decide whether a simulated retry has reached its deadline. */
	if (mode && (!strcmp(mode, "offline") || !strcmp(mode, "wifi-retry"))) {
		return 1 + advance;
	}
	struct timespec t;
	clock_gettime(CLOCK_MONOTONIC, &t);
	return t.tv_sec * 1000LL + t.tv_nsec / 1000000 + advance;
}

void k_work_reschedule(struct k_work_delayable *w, unsigned delay)
{
	/* Secret cleanup uses a separate one-second timer. */
	if (delay != 1000) {
		retry = w;
		w->due = delay;
	}
}

void k_work_cancel_delayable(struct k_work_delayable *w) { w->due = 0; }
void k_sleep(int ms)
{
#ifndef QUEUE_TEST_110
	if (phone_fd >= 0 && upload_state.relaying) {
		from_phone(ms);
		return;
	}
#endif
	advance += ms;
	/* Hand the CPU to the worker when a BLE command asks an automatic
	 * association to yield. The worker must be able to take upload_lock. */
	if (run_cancelled_worker) {
		assert(!upload_lock.held && transfer_cancelled());
		run_cancelled_worker = false;
		worker(PAUSED);
	}
}
void k_sem_give(struct k_sem *s) { s->count = 1; }

void k_sem_take(struct k_sem *s, int timeout)
{
#ifdef UPLOAD_LIVE
	if (!s->count && timeout != K_FOREVER &&
	    (!strcmp(mode, "stream") || !strcmp(mode, "relay-stream") || !strcmp(mode, "relay-empty-stream"))) {
		deliver_live_frames();
		assert(s->count);
	}
#endif
	if (!s->count) {
		/* End the worker's infinite loop at the next blocking wait. */
		longjmp(idle, 1);
	}
	s->count--;
}

size_t bin2hex(const uint8_t *src, size_t n, char *out, size_t len)
{
	assert(n * 2 < len);
	for (size_t i = 0; i < n; i++) {
		snprintf(out + 2 * i, 3, "%02x", src[i]);
	}
	return n * 2;
}

int at_server_register_cmd(const struct at_command *cmd)
{
	assert(count < COMMAND_COUNT);
	commands[count++] = cmd;
	return 0;
}

void display_post_notice(const char *headline, const char *reason)
{
	if (!strcmp(headline, "Confirm code")) {
		assert(strlen(reason) == 6);
		memcpy(notice, reason, sizeof(notice));
	}
}

void display_post_error(const char *headline, const char *reason) { assert(0); }
void storage_card_hold(void) { assert(!holds++); }
void storage_card_release(void) { assert(holds-- == 1); }
int storage_ensure_mounted(void) { return mounted ? 0 : -EIO; }

/* Use the same REC/YYYYMMDD/HH/MM/SS/<group>/NNNN.opus layout as
 * storage.c. The POSIX fixture keeps the emulated volume under /lfs/SD. */
static int test_session_dir(const char *sid, char *dst, size_t n)
{
	assert(strlen(sid) == 14);
	int used = snprintf(dst, n, "/lfs/SD/REC/%.8s/%.2s/%.2s/%.2s",
			    sid, sid + 8, sid + 10, sid + 12);
	assert(used > 0 && (size_t)used < n);
	return used;
}

int storage_build_chunk_path(const char *sid, uint32_t idx, char *dst, size_t n)
{
	int used = test_session_dir(sid, dst, n);
	assert(idx && (size_t)snprintf(dst + used, n - used, "/%u/%04u.opus",
				       (idx - 1) / 100, idx) < n - used);
	return 0;
}

int storage_build_session_metadata_path(const char *sid, char *dst, size_t n)
{
	int used = test_session_dir(sid, dst, n);
	assert((size_t)snprintf(dst + used, n - used, "/session.json") < n - used);
	return 0;
}

int storage_build_marks_path(const char *sid, char *dst, size_t n)
{
	int used = test_session_dir(sid, dst, n);
	assert((size_t)snprintf(dst + used, n - used, "/marks.bin") < n - used);
	return 0;
}

#ifndef QUEUE_TEST_110
void storage_prune_uploaded(const char *sid, uint16_t files)
{
	char path[STORAGE_PATH_MAX];

	assert(holds && (connected || upload_relay_connected()) && files == 2 && !recording);
	int end = test_session_dir(sid, path, sizeof(path));
	strcpy(path + end, "/0");
	(void)rmdir(path + 5);
	path[end] = 0;
	(void)rmdir(path + 5);
}

/* Compile the real read-only catalog and session inspector against this SD. */
#define STORAGE_BASE_PATH "/lfs/SD/REC"
#define sd_mounted mounted
static bool session_is_live(const char *sid) { return recording; }
static void settle_interrupted_session(const char *sid, const struct storage_session_info *s)
{
	assert(!"backfill must not rewrite interrupted session metadata");
}
#include "catalog.inc"
#undef sd_mounted
#endif

int clip_post_event(enum clip_event event)
{
	assert(event == CLIP_EVENT_START && !transfer_is_active() && !connected && !holds);
	starts++;
	return 0;
}

int clip_post_event_sync(enum clip_event event, struct clip_event_result_info *info)
{
	assert(!upload_lock.held);
	if (event == CLIP_EVENT_WIFI_ON) {
		assert(state == CLIP_STATE_IDLE && !connected && profile < 5);
		state = CLIP_STATE_WIFI_SYNC;
		connected = !join_result[profile];
		attempts++;
	} else {
		assert(event == CLIP_EVENT_WIFI_OFF);
		state = CLIP_STATE_IDLE;
		connected = false;
	}
	info->result = CLIP_EVENT_OK;
	return 0;
}

void wifi_select_profile(const struct upload_profile *p)
{
	if (p) {
		profile = p->ssid[0] - '0';
	}
}

int wifi_wait_ops_done(k_timeout_t timeout)
{
	return state == CLIP_STATE_IDLE ? 0 : join_result[profile];
}

#ifdef UPLOAD_LIVE
static unsigned ps_timeout = 600;
unsigned int wifi_sta_ps_config(unsigned int ms)
{
	if (ms != (unsigned)-1) {
		ps_timeout = ms;
	}
	return ps_timeout;
}

int wifi_request_async(bool on)
{
	assert(!upload_lock.held && state == CLIP_STATE_RECORDING);
	assert(ps_timeout == 80 && !holds);
	if (on) {
		assert(!connected && profile < 5);
		connected = !join_result[profile];
		attempts++;
	} else {
		connected = false;
	}
	return 0;
}
#endif

int wifi_scan_networks(char *out, size_t n) { return 0; }

void wifi_activity_touch(void)
{
	assert(connected && holds == 1 && !upload_lock.held);
	if (!strcmp(mode, "auto-close") && !checked_active_upload && upload_state.done >= 100000) {
		char scan[24];

		assert(!strcmp(upload_state.phase, "sending"));
		command("UP", AT_CMD_TYPE_READ, NULL, "\"wifi_probe\":false");
		command("UP", AT_CMD_TYPE_READ, NULL, "\"wifi_edit\":true");
		command("CFG", AT_CMD_TYPE_SET, "B,H,2", "\"ok\":true");
		command("CFG", AT_CMD_TYPE_SET, "D,0,0134", "\"ok\":true");
		command("CFG", AT_CMD_TYPE_SET, "C", "\"ok\":true");
		assert(!upload_state.joined && upload_state.profile == -1 && connected);
		assert(transfer_scan(scan, sizeof(scan)) == -EBUSY);
		assert(!transfer_cancelled());
		checked_active_upload = true;
	}
	if (upload_state.done >= 100000 && !strcmp(mode, "preempt")) {
		transfer_preempt_for_recording();
	} else if (upload_state.done >= 220000 && !strcmp(mode, "battery")) {
		allowed = false;
	} else if (upload_state.done >= 340000 && !strcmp(mode, "powercut")) {
		_exit(73);
	} else if (!strcmp(mode, "receipt-loss")) {
		fault = "rename";
	}
}

static void command(const char *name, int type, const char *args, const char *expected)
{
	struct at_cmd_ctx ctx = {
		.name = name, .type = type, .args = args,
		.transport_type = TRANSPORT_TYPE_BLE, .link_epoch = epoch,
	};

	for (int i = 0; i < count; i++) {
		if (strcmp(commands[i]->name, name)) {
			continue;
		}
		int n = commands[i]->handler(&ctx, response, sizeof(response));
		assert(n > 0 && (size_t)n < sizeof(response) && strlen(response) == (size_t)n);
		assert(response[n-1] == '\n');
		/* Never print an AT argument or the raw response on failure. */
		if (!strstr(response, expected)) {
			fprintf(stderr, "unexpected reply for %s, expected %s\n", name, expected);
			abort();
		}
		return;
	}
	assert(0);
}

#define OK "\"ok\":true"
#define SET(name, args) command(name, AT_CMD_TYPE_SET, args, OK)
#define CHECK(name, expected) command(name, AT_CMD_TYPE_READ, NULL, expected)
static void confirm(void)
{
	command("OWN", AT_CMD_TYPE_EXEC, NULL, OK);
	SET("OWN", notice);
	assert(upload_owner_present(epoch));
}

static void stage(char kind, const uint8_t *bytes, size_t len, const char *expected)
{
	char arg[64];

	snprintf(arg, sizeof(arg), "B,%c,%zu", kind, len);
	SET("CFG", arg);
	for (size_t offset = 0; offset < len;) {
		int n = snprintf(arg, sizeof(arg), "D,%zu,", offset);

		size_t part = MIN((20 - strlen("AT+CFG=") - n) / 2, len - offset);
		assert(part > 0);
		bin2hex(bytes + offset, part, arg + n, sizeof(arg) - n);
		offset += part;
		assert(strlen(arg) + strlen("AT+CFG=") <= 20);
		SET("CFG", arg);
	}
	command("CFG", AT_CMD_TYPE_SET, "C", expected);
	mbedtls_platform_zeroize(arg, sizeof(arg));
}

static void configure(uint8_t *grant)
{
	uint8_t p[24] = {3, '0', ',', '='};
	struct upload_config cfg;

	assert(!upload_config_read(&cfg) && !cfg.count && !cfg.automatic);
	CHECK("NET", "\"profiles\":[]");
	command("CFG", AT_CMD_TYPE_SET, "B,T,88", "control_denied");
	assert(!upload_owner_present(epoch));
	SET("CFG", "B,H,10");
	epoch++;
	command("CFG", AT_CMD_TYPE_SET, "C", "control_timeout");
	SET("CFG", "B,H,10");
	advance += 61000;
	command("CFG", AT_CMD_TYPE_SET, "C", "control_timeout");
	memset(p + 4, 'x', sizeof(p) - 4);
	for (unsigned i = 0; i <= 5; i++) {
		p[1] = '0' + i;
		stage('H', p, sizeof(p), i == 5 ? "profiles_full" : OK);
	}
#ifndef QUEUE_TEST_110
	/* The third profile is intentionally open. Both JOIN_ONLY and the
	 * DTLS fallback path must be able to use it without an invented PSK. */
	p[1] = '2';
	stage('H', p, 4, OK);
	CHECK("NET", "\"open_mask\":4");
#endif
	p[1] = '0';
	p[4] = 'y';
	stage('H', p, sizeof(p), OK);
	CHECK("NET", "302c3d");
	assert(!strstr(response, "xxxx") && !strstr(response, "78787878"));
	SET("NET", "M,2,0");
#ifndef QUEUE_TEST_110
	CHECK("NET", "\"open_mask\":1");
#endif
	assert(!upload_config_read(&cfg) && cfg.count == 5 && cfg.profiles[0].ssid[0] == '2');
	SET("NET", "M,0,2");
	SET("NET", "D,4");
	assert(!upload_config_read(&cfg) && cfg.count == 4 && cfg.profiles[0].password[0] == 'y');
	assert(!upload_owner_present(epoch));
	command("CFG", AT_CMD_TYPE_SET, "B,T,88", "control_denied");
	confirm();
	stage('T', grant, GRANT_SIZE, OK);
	assert(!upload_owner_present(epoch));
#ifndef QUEUE_TEST_110
	CHECK("UP", "\"backfill\":true");
	assert(!upload_config_read(&cfg) && cfg.automatic);
	assert(retry && retry->due);
#endif
	command("UP", AT_CMD_TYPE_SET, "A,1", "control_denied");
	confirm();
	grant[GRANT_PORT] ^= 1;
	stage('T', grant, GRANT_SIZE, "invalid_parameter");
	grant[GRANT_PORT] ^= 1;
	assert(!upload_config_read(&cfg) && !memcmp(grant, cfg.grant, GRANT_SIZE));
	mbedtls_platform_zeroize(&cfg, sizeof(cfg));
#ifndef QUEUE_TEST_110
	/* The setup test changes the BLE epoch and advances time by a minute.
	 * Only the final verified link can offer the relay. */
	if (phone_fd >= 0) {
		from_phone(20000);
		assert(upload_relay_offered());
	}
#endif
}

static void worker(enum upload_reason reason)
{
	assert(transfer_is_active());
	if (!setjmp(idle)) {
		run_upload_task();
	}
	assert(!transfer_is_active() && !holds && !connected && state == CLIP_STATE_IDLE);
	if (upload_state.reason != reason) {
		fprintf(stderr, "got %s, expected %s\n",
		        upload_reason_string(upload_state.reason), upload_reason_string(reason));
		abort();
	}
}

static void fire_timer(void)
{
	assert(retry && retry->due);
	advance += retry->due;
	retry->due = 0;
	retry->fn(NULL);
}

static void job(unsigned n, bool persisted, bool automatic)
{
	struct upload_job j;
	assert(!upload_job_read(n, &j));
	assert(j.persisted == persisted && j.automatic == automatic && j.bytes == BYTES && j.files == 2);
	assert(!strcmp(j.sid, n ? AUTO : MANUAL));
}

static void enqueue(void)
{
	assert(upload_owner_present(epoch));
	transfer_enqueue(MANUAL, 2, BYTES);
	job(0, false, FIRST_JOB_AUTO);
#ifdef QUEUE_TEST_110
	SET("UP", "A,1");
	transfer_kick();
	fire_timer();
	assert(!transfer_is_active());
#else
	command("UP", AT_CMD_TYPE_SET, "A,0", "invalid_parameter");
#endif
	transfer_enqueue(AUTO, 2, BYTES);
	job(1, false, true);
	assert(upload_state.queued == 2);
}

#ifndef QUEUE_TEST_110
static void sign_test(const uint8_t *key, const void *message, size_t len, uint8_t *tag)
{
	psa_key_attributes_t attr = PSA_KEY_ATTRIBUTES_INIT;
	mbedtls_svc_key_id_t id = MBEDTLS_SVC_KEY_ID_INIT;
	const psa_algorithm_t alg = PSA_ALG_HMAC(PSA_ALG_SHA_256);
	size_t written = 0;

	psa_set_key_type(&attr, PSA_KEY_TYPE_HMAC);
	psa_set_key_usage_flags(&attr, PSA_KEY_USAGE_SIGN_MESSAGE);
	psa_set_key_algorithm(&attr, alg);
	assert(psa_import_key(&attr, key, 32, &id) == PSA_SUCCESS);
	psa_reset_key_attributes(&attr);
	assert(psa_mac_compute(id, alg, message, len, tag, 32, &written) == PSA_SUCCESS);
	assert(written == 32 && psa_destroy_key(id) == PSA_SUCCESS);
}

static void change_domain(uint8_t *grant)
{
	struct upload_config before, after;
	uint8_t setup[GRANT_SIZE + UPLOAD_HOST_MAX];
	const char next[] = "next.example.test";
	uint8_t named[sizeof(next) - 1 + 32];
	char message[128];

	/* Longest DNS name, fragmented at the smallest supported MTU. */
	memcpy(setup, grant, GRANT_SIZE);
	setup[GRANT_ROUTE] = GRANT_ROUTE_DNS;
	for (int i = 0; i < UPLOAD_HOST_MAX; ++i) {
		setup[GRANT_SIZE + i] = i % 64 == 63 ? '.' : 'a';
	}
	stage('T', setup, sizeof(setup), OK);
	CHECK("UP", "\"host\":\"aaaa");
	CHECK("UP", "\"server\":\"id:c000027b\"");
	assert(!upload_config_read(&before) && strlen(before.hostname) == UPLOAD_HOST_MAX);
	assert(!memcmp(setup + GRANT_SIZE, before.hostname, UPLOAD_HOST_MAX));
	assert(!upload_owner_present(epoch));
	command("CFG", AT_CMD_TYPE_SET, "B,T,341", "control_denied");
	confirm();
	setup[GRANT_SIZE + 10] = 0;
	stage('T', setup, sizeof(setup), "invalid_parameter");
	assert(!upload_config_read(&after) && !memcmp(&before, &after, sizeof(before)));
	SET("UP", "L,0");
	epoch++;
	assert(!upload_config_read(&before) && before.flags == UPLOAD_LIVE_OFF);
	for (unsigned attempt = 0; attempt < 4; ++attempt) {
		SET("UP", "N");
		const char *nonce = strstr(response, "\"nonce\":\"");
		assert(nonce && strlen(nonce + 9) >= 32);
		int n = snprintf(message, sizeof(message), "clip-route/1 %.32s %s", nonce + 9, next);
		memcpy(named, next, sizeof(next) - 1);
		sign_test(grant + GRANT_KEY, message, n, named + sizeof(next) - 1);
		if (attempt == 0) {
			named[0] = 'f'; /* different domain */
		} else if (attempt == 1) {
			advance += 61000;
		} else if (attempt == 2) {
			++epoch;
		}
		stage('N', named, sizeof(named), attempt == 3 ? OK : "control_denied");
		assert(!upload_config_read(&after));
		if (attempt < 3) {
			assert(!memcmp(&before, &after, sizeof(before)));
		}
	}
	stage('N', named, sizeof(named), "control_denied");
	CHECK("UP", "\"host\":\"next.example.test\"");
	strcpy(before.hostname, next);
	memset(before.hostname + sizeof(next), 0, sizeof(before.hostname) - sizeof(next));
	assert(!memcmp(&before, &after, sizeof(before)));
	/* A normal signed key renewal must keep the new DNS destination. */
	uint8_t renewal[GRANT_SIZE + 32];
	memcpy(renewal, grant, GRANT_SIZE);
	++renewal[GRANT_HANDLE];
	++renewal[GRANT_KEY];
	memcpy(message, "clip-renew/1 ", 13);
	memcpy(message + 13, renewal, GRANT_SIZE);
	sign_test(grant + GRANT_KEY, message, 13 + GRANT_SIZE, renewal + GRANT_SIZE);
	stage('R', renewal, sizeof(renewal), OK);
	assert(!upload_config_read(&after) && !strcmp(after.hostname, next));
	assert(after.grant[GRANT_ROUTE] == GRANT_ROUTE_DNS && after.flags == UPLOAD_LIVE_OFF);
	assert(upload_state.count == 2 && upload_state.queued == 2);
	confirm();
	SET("UP", "X");
	assert(!upload_config_read(&after) && !after.hostname[0] && !after.grant[0]);
	confirm();
	memcpy(setup + GRANT_SERVER, (const uint8_t[]){ 0xfe, 2, 0xa1, 0x45 }, 4);
	memcpy(setup + GRANT_SIZE, next, sizeof(next) - 1);
	stage('T', setup, GRANT_SIZE + sizeof(next) - 1, OK);
	CHECK("UP", "\"server\":\"id:fe02a145\"");
	CHECK("UP", "\"host\":\"next.example.test\"");
	puts("DNS setup, route proof, link/expiry/replay, renewal and pending queue PASS");
}
#endif

#ifdef UPLOAD_LIVE
static unsigned delivered, test_frames = 217;
static void deliver_live_frames(void)
{
	uint8_t frame[82];
	assert(delivered < test_frames);
	unsigned n = MIN(25U, test_frames - delivered);
	assert(recording && (connected || upload_relay_connected()) && state == CLIP_STATE_RECORDING && !holds);
	assert(!upload_lock.held && ps_timeout == 80);
	/* Every 25 captured frames must reach the server before the next batch. */
	struct upload_live st;
	upload_live_snapshot(&st);
	assert(st.captured == delivered && st.confirmed == delivered);
	if (test_frames > 217) {
		if (delivered && delivered % 1500 == 0) {
			printf("Confirmed %u s on the same BLE link without a phone timer\n", delivered / 50);
			fflush(stdout);
		}
		usleep(n * 20000);
	}
	command("UP", AT_CMD_TYPE_SET, "V", "\"recording\":true");
	if (!delivered && !strcmp(mode, "relay-empty-stream")) {
		CHECK("UP", "\"relaying\":true");
		CHECK("NET", "\"profiles\":[]");
		command("UP", AT_CMD_TYPE_SET, "L,0", "busy");
	} else if (!delivered && phone_fd >= 0) {
		struct upload_config before, after;
		uint8_t network[] = {1, '4'};
		CHECK("UP", "\"relaying\":true");
		CHECK("UP", "\"wifi_edit\":true");
		CHECK("UP", "\"wifi_idle\":false");
		assert(!upload_config_read(&before));
		stage('H', network, sizeof(network), OK);
		SET("NET", "M,4,0");
		SET("NET", "D,2");
		CHECK("NET", "\"open_mask\":5");
		assert(!upload_config_read(&after) && after.count == 4);
		assert(!strcmp(after.profiles[0].ssid, "4") && after.profiles[0].open);
		assert(!memcmp(before.grant, after.grant, GRANT_SIZE) && before.flags == after.flags);
		command("NET", AT_CMD_TYPE_SET, "C,0", "busy");
		command("CFG", AT_CMD_TYPE_SET, "B,T,88", "busy");
		command("CFG", AT_CMD_TYPE_SET, "B,R,120", "busy");
		command("FWUP", AT_CMD_TYPE_EXEC, NULL, "busy");
		assert(!transfer_cancelled() && upload_relay_connected());
		puts("PASS edit Wi-Fi and read status during live BLE relay, no radio or grant changes");
	}
	for (unsigned i = 0; i < n; i++) {
		assert(fread(frame, 1, 82, stdin) == 82 && frame[0] == 80 && !frame[1]);
		transfer_live_frame(frame + 2, 80);
	}
	delivered += n;
	if (delivered == test_frames) {
		transfer_live_end(true);
	}
}

static void live_online(uint8_t *grant)
{
	const bool no_wifi = !strcmp(mode, "relay-empty-stream");
	if (no_wifi) {
		/* First setup with no Wi-Fi at all. There must be no AT+NET edit,
		 * no attempt to associate, and no local release from a test. */
		CHECK("NET", "\"profiles\":[]");
		confirm();
		stage('T', grant, GRANT_SIZE, OK);
		command("UP", AT_CMD_TYPE_SET, "T", "no_profile");
		assert(!transfer_live_enabled());
		from_phone(20000);
		assert(upload_relay_offered());
		confirm();
		SET("UP", "L,0");
		assert(!transfer_live_enabled());
		command("UP", AT_CMD_TYPE_SET, "L,1", "control_denied");
		confirm();
		SET("UP", "L,1");
		command("NET", AT_CMD_TYPE_SET, "C,0", "no_profile");
		CHECK("UP", "\"relay_ready\":true");
		CHECK("UP", "\"relay_verified\":false");
		SET("UP", "T");
		worker(REASON_NONE);
		CHECK("UP", "\"relay_verified\":true");
		assert(!attempts && upload_state.authorized && upload_state.verified && !upload_state.joined);
		assert(!upload_state.persisted && !upload_state.count && !upload_state.relaying);
		puts("PASS BLE-only activation, test and live off/on with zero saved networks");
		/* The iPhone's timer has not fired for three minutes. A new
		 * recording must wake its existing, verified BLE link on demand. */
		advance += 180000;
		assert(upload_relay_offered() && !upload_relay_matches(grant, false));
	} else {
		configure(grant);
	}
	assert(transfer_live_enabled());
	state = CLIP_STATE_RECORDING;
	recording = true;
	transfer_live_begin(AUTO, false);
	assert(transfer_is_active());
	if (!setjmp(idle)) {
		run_upload_task();
	}
	assert(!transfer_is_active() && !connected && !holds && ps_timeout == 600);
	assert(delivered == test_frames && !upload_state.queued && !upload_state.persisted);
	assert(upload_state.authorized && upload_state.verified);
	assert(upload_state.joined == (phone_fd < 0));
	assert(state == CLIP_STATE_RECORDING);
	assert(no_wifi ? !attempts : (attempts == 1 && profile == 0));
	if (no_wifi) {
		assert(offer_requests == 1);
		puts("PASS live after 180s idle, one BLE request and a fresh Dart offer");
	}
	char confirmed[48];
	snprintf(confirmed, sizeof(confirmed), "\"confirmed_frames\":%u", test_frames);
	command("UP", AT_CMD_TYPE_SET, "V", confirmed);
	assert(strstr(response, "\"recording\":false") && strstr(response, "\"streaming\":false"));
	recording = false;
	state = CLIP_STATE_IDLE;
	transfer_enqueue(AUTO, 2, test_frames * 82);
	assert(upload_state.queued == 1 && upload_state.count == 1);
	struct upload_job j;
	assert(!upload_job_read(0, &j) && !j.persisted && j.automatic && !strcmp(j.sid, AUTO));
	printf("PASS %u half-second bursts + %u-frame tail, untouched archive until local close\n",
	       test_frames / 25, test_frames % 25);
}

static void live_offline(uint8_t *grant)
{
	uint8_t packet[80] = {0xb8};

	assert(transfer_live_enabled());
	CHECK("UP", "\"live\":true");
	command("UP", AT_CMD_TYPE_SET, "V", "\"enabled\":true");
	command("UP", AT_CMD_TYPE_SET, "A,0", "invalid_parameter");
	advance += 61000;
	command("UP", AT_CMD_TYPE_SET, "L,1", "authorization_required");
	confirm();
	SET("UP", "L,1");
	assert(!upload_owner_present(epoch) && transfer_live_enabled());
	allowed = false;
	assert(!transfer_live_enabled());
	allowed = true;
	ota = true;
	assert(!transfer_live_enabled());
	ota = false;
	confirm();
	SET("UP", "L,0");
	assert(!transfer_live_enabled());
	confirm();
	SET("UP", "L,1");
	confirm();
	stage('T', grant, GRANT_SIZE, OK);
	assert(transfer_live_enabled());
	confirm();
	SET("UP", "L,0");
	confirm();
	stage('T', grant, GRANT_SIZE, OK);
	assert(!transfer_live_enabled());
	confirm();
	SET("UP", "L,1");
	assert(transfer_live_enabled());

	state = CLIP_STATE_RECORDING;
	recording = true;
	for (unsigned i = 0; i < 4; i++) {
		join_result[i] = -ENOENT;
	}
	transfer_live_begin(AUTO, false);
	assert(transfer_is_active());
	command("UP", AT_CMD_TYPE_SET, "L,0", "busy");
	command("FWUP", AT_CMD_TYPE_EXEC, NULL, "busy");
	for (unsigned i = 0; i < 423; i++) {
		transfer_live_frame(packet, sizeof(packet));
	}
	command("UP", AT_CMD_TYPE_SET, "V", "\"captured_frames\":423");
	if (!setjmp(idle)) {
		run_upload_task();
	}
	assert(!transfer_is_active() && !connected && !holds && ps_timeout == 600);
	assert(attempts == 1 && upload_state.queued == 2 && retry->due == 30000);
	/* Pausing and resuming the recording must respect the same deadline. */
	transfer_live_end(false);
	advance += 3000;
	transfer_live_begin(AUTO, true);
	assert(!transfer_is_active() && retry->due == 27000);
	const unsigned delays[] = {60000, 120000, 180000, 240000, 300000, 300000};
	for (unsigned i = 0; i < ARRAY_SIZE(delays); ++i) {
		fire_timer();
		assert(transfer_is_active());
		if (!setjmp(idle)) {
			run_upload_task();
		}
		assert(!transfer_is_active() && !connected && !holds && ps_timeout == 600);
		assert(attempts == i + 2 && retry->due == delays[i] && profile == (i + 1) % 4);
	}
	command("UP", AT_CMD_TYPE_SET, "V", "\"reason\":\"ap_not_found\"");
	fire_timer();
	assert(transfer_is_active());
	transfer_live_end(false);
	if (!setjmp(idle)) {
		run_upload_task();
	}
	assert(!transfer_is_active() && !connected);
	transfer_live_begin(AUTO, true);
	transfer_live_frame(packet, sizeof(packet));
	transfer_live_end(true);
	if (!setjmp(idle)) {
		run_upload_task();
	}
	assert(!transfer_is_active() && !connected && state == CLIP_STATE_RECORDING);
	command("UP", AT_CMD_TYPE_SET, "V", "\"captured_frames\":424");
	job(0, false, FIRST_JOB_AUTO);
	job(1, false, true);
	recording = false;
	state = CLIP_STATE_IDLE;
	confirm();
	SET("UP", "L,0");
	assert(!transfer_live_enabled());
	confirm();
	attempts = 0;
	memset(join_result, 0, sizeof(join_result));
	puts("live: default on, explicit opt-out persists, owner expiry, rotation, offline backoff, pause, priority, OTA gate PASS");
}
#endif

#ifndef QUEUE_TEST_110
static void wifi_retry(void)
{
	const unsigned delays[] = {30000, 60000, 120000, 180000, 240000, 300000, 300000, 300000};
	char scan[24];
	struct upload_config cfg;

	for (unsigned i = 0; i < 4; ++i) {
		join_result[i] = -ENOENT;
	}
	/* A missing AP must not consume the whole saved list in a single
	 * busy window. Rotate through it, including the open network. */
	for (unsigned i = 0; i < ARRAY_SIZE(delays); ++i) {
		fire_timer();
		worker(AP_MISSING);
		assert(attempts == i + 1 && profile == i % 4);
		assert(retry->due == delays[i] && upload_state.queued == 2);
		assert(!upload_is_busy());
		/* Recording STOP, an explicit scan and even a stale Zephyr work
		 * callback must not bring forward the next background join. */
		transfer_kick();
		assert(!transfer_scan(scan, sizeof(scan)));
		assert(retry->due == delays[i]);
		advance += 3000;
		retry->fn(NULL);
		assert(!transfer_is_active() && attempts == i + 1);
		assert(retry->due == delays[i] - 3000);
	}
	/* Simulate a password sheet opened before the scheduled retry. */
	fire_timer();
	CHECK("UP", "\"wifi_probe\":true");
	run_cancelled_worker = true;
	SET("CFG", "B,H,2");
	assert(!run_cancelled_worker && !transfer_is_active());
	SET("CFG", "D,0,0134");
	/* A due timer between fragments cannot claim the radio. */
	transfer_kick();
	advance += 3000;
	retry->fn(NULL);
	assert(!transfer_is_active());
	SET("CFG", "C");
	assert(!upload_config_read(&cfg) && cfg.count == 5 && cfg.profiles[4].open);
	assert(retry->due == 2000);
	join_result[4] = -EADDRNOTAVAIL;
	fire_timer();
	worker(DHCP_FAILED);
	assert(profile == 4 && retry->due == 30000);
	/* A manual test can jump the queue. A successful join resets backoff. */
	join_result[4] = 0;
	SET("NET", "C,4");
	CHECK("UP", "\"wifi_probe\":false");
	command("CFG", AT_CMD_TYPE_SET, "B,T,88", "busy");
	worker(REASON_NONE);
	assert(profile == 4 && upload_state.joined && retry->due == 2000);
	join_result[4] = -ENOENT;
	fire_timer();
	worker(AP_MISSING);
	assert(retry->due == 30000);
	fire_timer();
	run_cancelled_worker = true;
	assert(!transfer_scan(scan, sizeof(scan)));
	assert(!run_cancelled_worker && !transfer_is_active() && retry->due);
	fire_timer();
	run_cancelled_worker = true;
	SET("NET", "C,1");
	assert(!run_cancelled_worker);
	worker(AP_MISSING);
	assert(profile == 1 && upload_state.queued == 2);
	/* An abandoned edit cannot block uploads indefinitely. An expired
	 * commit cannot overwrite the saved credentials or reset backoff. */
	assert(retry->due == 60000);
	SET("CFG", "B,H,4");
	SET("CFG", "D,0,03302c3d"); /* Would switch the first profile to open. */
	advance += 20000; /* An early wake during an edit respects both deadlines. */
	retry->fn(NULL);
	assert(!transfer_is_active() && retry->due == 40000);
	advance += 39999;
	retry->fn(NULL);
	assert(!transfer_is_active() && retry->due == 1);
	join_result[0] = -EACCES;
	fire_timer();
	worker(BAD_PASSWORD);
	assert(profile == 0 && retry->due == 120000);
	command("CFG", AT_CMD_TYPE_SET, "C", "control_timeout");
	/* A different BLE connection must not inherit a stale editor. */
	SET("CFG", "B,H,4");
	SET("CFG", "D,0,03302c3d");
	epoch++;
	join_result[1] = -ETIMEDOUT;
	fire_timer();
	worker(NETWORK_FAILED);
	assert(profile == 1 && retry->due == 180000);
	command("CFG", AT_CMD_TYPE_SET, "C", "control_timeout");
	assert(!upload_config_read(&cfg) && cfg.count == 5 && cfg.profiles[4].open);
	assert(!cfg.profiles[0].open && cfg.profiles[0].password[0] == 'y');
	mbedtls_platform_zeroize(&cfg, sizeof(cfg));
	job(0, false, true);
	job(1, false, true);
	puts("Wi-Fi retry 30/60/120/180/240/300/300, priority scan, edit expiry, disconnect and manual join PASS");
}
#endif

static void no_network(void)
{
	/* This scenario never attempts a DTLS connection. */
#ifndef QUEUE_TEST_110
	epoch = 0;
	CHECK("LS", "control_denied");
	CHECK("UP", "control_denied");
	command("CFG", AT_CMD_TYPE_SET, "B,H,10", "control_denied");
	epoch = 23;
	assert(!upload_owner_present(epoch));
	CHECK("UP", "provisioned");
	CHECK("LS", AUTO);
	assert(strstr(response, MANUAL) && !strstr(response, ".opus") &&
	       !strstr(response, "tag") && !strstr(response, "key") && !strstr(response, "path"));
	SET("LS", AUTO);
	assert(strstr(response, MANUAL) && !strstr(response, AUTO));
	command("LS", AT_CMD_TYPE_SET, MANUAL, "\"sessions\":[]");
	command("LS", AT_CMD_TYPE_SET, "../", "invalid_parameter");
	recording = true;
	CHECK("LS", "busy");
	recording = false;
	ota = true;
	CHECK("LS", "busy");
	ota = false;
	mounted = false;
	CHECK("LS", "storage_error");
	mounted = true;
	assert(!upload_owner_present(epoch));
	puts("paired catalog: no code, exclusive cursor, no audio, busy and SD failure PASS");
	confirm();
#endif
	upload_state.new_bytes = 65536;
	upload_state.handshake_ms = 77;
	upload_state.first_ms = 63;
	upload_state.failures[3] = AP_MISSING;
	SET("NET", "C,2");
	worker(REASON_NONE);
#ifdef QUEUE_TEST_110
	/* Known in 1.1.0: JOIN_ONLY leaves the last file's metrics intact. */
	command("UP", AT_CMD_TYPE_SET, "M", "\"new_bytes\":65536");
	assert(!strstr(response, "band_mhz"));
	assert(!upload_state.persisted);
#else
	command("UP", AT_CMD_TYPE_SET, "M", "\"new_bytes\":0");
	assert(strstr(response, "\"band_mhz\":5000,\"channel\":36,\"rssi_dbm\":-63"));
	assert(!upload_state.handshake_ms && !upload_state.first_ms && !upload_state.failures[3]);
#endif
	assert(attempts == 1 && profile == 2 && upload_state.joined && !upload_state.authorized);
	join_result[0] = -EACCES;
	join_result[1] = -EADDRNOTAVAIL;
	join_result[2] = -ENOENT;
	join_result[3] = -EIO;
	SET("UP", "S");
	worker(NETWORK_FAILED);
	assert(attempts == 5 && upload_state.queued == 2);
#ifndef QUEUE_TEST_110
	command("UP", AT_CMD_TYPE_SET, "M", "\"band_mhz\":0,\"channel\":0,\"rssi_dbm\":0");
#endif
	CHECK("UP", "\"wrong_password\",\"dhcp_failed\",\"ap_not_found\",\"wifi_failed\"");
	assert(retry->due == 30000);
#ifndef QUEUE_TEST_110
	const char *failed_phase = upload_state.phase;
	confirm();
	CHECK("LS", AUTO);
	assert(upload_state.phase == failed_phase && retry->due == 30000);
#endif
	fire_timer();
#ifdef QUEUE_TEST_110
	worker(NETWORK_FAILED);
#else
	/* The successful diagnostic selected profile 2. */
	worker(AP_MISSING);
	assert(attempts == 6 && profile == 2);
#endif
	assert(retry->due == 60000 && upload_state.queued == 2);
	allowed = false;
	fire_timer();
	assert(!transfer_is_active() && upload_state.reason == LOW_BATTERY && retry->due == 30000);
	allowed = true;
	recording = true;
	command("UP", AT_CMD_TYPE_SET, "S", "busy");
	recording = false;
	ota = true;
	command("NET", AT_CMD_TYPE_SET, "C,2", "busy");
	ota = false;
	assert(transfer_claim_idle());
	command("UP", AT_CMD_TYPE_SET, "S", "busy");
#ifndef QUEUE_TEST_110
	/* A temporary SD/command reservation must not turn into a failed
	 * Wi-Fi attempt or start another full network backoff. */
	unsigned before = attempts;
	fire_timer();
	assert(!transfer_is_active() && attempts == before && retry->due == 2000);
#endif
	transfer_release_idle();
	advance += 2 * 86400000LL;
	CHECK("UP", "authorization_expired");
	confirm();
	command("UP", AT_CMD_TYPE_SET, "R,1", "authorization_expired");
}

static void isolation(uint8_t *grant)
{
	confirm();
	grant[GRANT_SCOPE] ^= 1;
	stage('T', grant, GRANT_SIZE, OK);
#ifdef QUEUE_TEST_110
	CHECK("UP", "\"auto\":false,\"queued\":0,\"count\":0");
#else
	CHECK("UP", "\"auto\":true,\"queued\":0,\"count\":0");
#endif
	confirm();
	command("UP", AT_CMD_TYPE_SET, "R,0", "no_pending_job");
	grant[GRANT_SCOPE] ^= 1;
	stage('T', grant, GRANT_SIZE, OK);
	assert(upload_state.count == 2 && upload_state.queued == 2);
	job(0, false, FIRST_JOB_AUTO);
	job(1, false, true);
	confirm();
	SET("UP", "X");
	CHECK("UP", "\"provisioned\":false");
	transfer_enqueue(AUTO, 2, BYTES);
	assert(!upload_state.count && !upload_state.queued);
	assert(!upload_owner_present(epoch));
}

static void online(void)
{
#ifdef QUEUE_TEST_110
	assert(upload_state.count == 2);
#else
	assert(upload_state.count == (!strcmp(mode, "revoked") ? 3 : 2));
#endif
	/* Failed WPA2 and DHCP on earlier profiles, then service reached on 3. */
	join_result[0] = -EACCES;
	join_result[1] = -EADDRNOTAVAIL;
#ifndef QUEUE_TEST_110
	if (!strcmp(mode, "manual-cleanup")) {
		confirm();
		transfer_enqueue("20261221000003", 2, BYTES);
		assert(upload_state.count == 3 && upload_state.queued == 1);
		SET("UP", "R,2");
		worker(REASON_NONE);
		assert(upload_state.persisted && !upload_state.cleaning && !upload_state.queued);
		command("UP", AT_CMD_TYPE_SET, "Q,2", "\"cleanup_pending\":false");
		command("UP", AT_CMD_TYPE_SET, "R,2", "no_pending_job");
		return;
	}
	if (!strncmp(mode, "cleanup-", 8)) {
		confirm();
		const bool interrupt = !strcmp(mode, "cleanup-cut");
		const bool failed = !strcmp(mode, "cleanup-fail");
		const bool changed = !strcmp(mode, "cleanup-changed");
		const bool resumed = !strcmp(mode, "cleanup-resume");

		if (failed) {
			fault = "unlink_error";
		}
		if (interrupt) {
			fault = "unlink_powercut";
		}
		assert(transfer_is_active() == false);
		assert(upload_state.cleaning == (failed ? 0 : 1));
		assert(upload_state.queued == (failed ? 2 : 1));
		/* Target this job for fault injection. A normal automatic drain
		 * also handles job 0, which is reserved for receipt-loss below. */
		SET("UP", "R,1");
		worker(failed ? STORAGE_FAILURE : changed ? FILE_CHANGED : REASON_NONE);
		assert(!interrupt);
		if (failed) {
			assert(upload_state.persisted && upload_state.done == BYTES);
			assert(upload_state.new_bytes <= BYTES - 340000);
			assert(upload_state.new_bytes + upload_state.resumed == BYTES);
			printf("reboot resumed, new audio bytes %u/%u\n", upload_state.new_bytes, BYTES);
		}
		assert(upload_state.cleaning == (resumed ? 0 : 1));
		assert(upload_state.queued == 1);
		job(0, false, FIRST_JOB_AUTO);
		job(1, true, true);
		command("UP", AT_CMD_TYPE_SET, "Q,1",
			resumed ? "\"cleanup_pending\":false" : "\"cleanup_pending\":true");
		return;
	}
#endif
	if (!strcmp(mode, "receipt-loss") || !strcmp(mode, "repeat")) {
		confirm();
		job(0, false, FIRST_JOB_AUTO);
		job(1, true, true);
		SET("UP", "R,0");
		if (!strcmp(mode, "receipt-loss")) {
			worker(STORAGE_FAILURE);
			assert(upload_state.queued == 1 && !upload_state.persisted);
			job(0, false, FIRST_JOB_AUTO);
		} else {
			worker(REASON_NONE);
			job(0, true, FIRST_JOB_AUTO);
			assert(!upload_state.queued && !upload_state.new_bytes && upload_state.persisted);
			command("UP", AT_CMD_TYPE_SET, "S", "no_pending_job");
		}
	} else if (!strcmp(mode, "revoked")) {
		confirm();
		SET("UP", "T");
		if (!setjmp(idle)) {
			run_upload_task();
		}
		assert(!transfer_is_active() && !connected && !upload_state.authorized &&
		       !upload_state.persisted && upload_state.reason != REASON_NONE);
		printf("revoked credential refused (%s)\n", upload_reason_string(upload_state.reason));
		return;
	} else {
		assert(upload_state.queued == 2);
		job(0, false, FIRST_JOB_AUTO);
		job(1, false, true);
#ifdef QUEUE_TEST_110
		epoch = 0;
		transfer_kick();
		fire_timer();
#else
		confirm();
		SET("UP", "R,1");
		epoch = 0;
#endif
		if (!strcmp(mode, "preempt")) {
			worker(PAUSED);
			assert(starts == 1 && upload_state.queued == 2 && !upload_state.persisted);
		} else if (!strcmp(mode, "battery")) {
			worker(LOW_BATTERY);
			assert(!allowed && upload_state.queued == 2 && !upload_state.persisted && retry->due);
		} else if (!strcmp(mode, "mount")) {
			mounted = false;
			worker(STORAGE_FAILURE);
			assert(upload_state.queued == 2 && !upload_state.persisted);
		} else if (!strcmp(mode, "swap")) {
			worker(FILE_CHANGED);
			assert(upload_state.queued == 2 && !upload_state.persisted);
		} else {
			assert(!strcmp(mode, "auto") || !strcmp(mode, "powercut"));
			worker(REASON_NONE);
			assert(!strcmp(mode, "auto") && upload_state.queued == 1 && upload_state.persisted);
			job(0, false, FIRST_JOB_AUTO);
			job(1, true, true);
			assert(upload_state.done == BYTES && upload_state.new_bytes <= BYTES - 340000);
#ifndef QUEUE_TEST_110
			assert(upload_state.new_bytes + upload_state.resumed == BYTES);
#endif
			printf("reboot resumed, new audio bytes %u/%u\n", upload_state.new_bytes, BYTES);
		}
	}
	assert(upload_state.authorized && upload_state.verified && upload_state.joined);
	assert(attempts == 3 && profile == 2 && upload_state.failures[0] == BAD_PASSWORD &&
	       upload_state.failures[1] == DHCP_FAILED);
}

int main(int argc, char **argv)
{
	uint8_t grant[GRANT_SIZE];

	assert(argc == 2 && !access(".isolated-queue-test", F_OK));
	mode = argv[1];
	assert(fread(id, 1, sizeof(id), stdin) == sizeof(id));
	assert(id[0] == 0xfe && id[1] == 0xed && !transfer_init() && count == COMMAND_COUNT);
#ifndef QUEUE_TEST_110
	if (!strcmp(mode, "domain")) {
		assert(fread(grant, 1, sizeof(grant), stdin) == sizeof(grant));
		configure(grant);
		enqueue();
		change_domain(grant);
		return 0;
	}
	if (!strcmp(mode, "auto-close")) {
		assert(!upload_state.count);
		epoch = 0;
		transfer_enqueue(AUTO, 2, BYTES);
		assert(upload_state.queued == 1 && retry->due);
		/* Leave the phone disconnected until all four saved networks
		 * have failed. A newly supplied fifth network must win immediately. */
		for (unsigned i = 0; i < 4; ++i) {
			join_result[i] = -ENOENT;
			fire_timer();
			worker(AP_MISSING);
			assert(attempts == i + 1 && profile == i && upload_state.queued == 1);
		}
		assert(retry->due == 180000);
		epoch = 42;
		const uint8_t new_profile[] = {1, '4', 'a', 'b', 'c', 'd', 'e', 'f', 'g', 'h'};
		stage('H', new_profile, sizeof(new_profile), OK);
		assert(retry->due == 2000 && !upload_owner_present(epoch));
		fire_timer();
		worker(REASON_NONE);
		assert(upload_state.count == 1 && !upload_state.queued && !upload_state.cleaning);
		assert(upload_state.persisted && attempts == 5 && profile == 4 && checked_active_upload);
		assert(!holds && !transfer_is_active() && !retry->due);
		puts("Offline recovery: new Wi-Fi wins, sending protected, DTLS receipt verified PASS");
		return 0;
	}
	if (!strcmp(mode, "empty-activation")) {
		assert(fread(grant, 1, sizeof(grant), stdin) == sizeof(grant));
		configure(grant);
		epoch = 0;
		fire_timer();
		worker(REASON_NONE);
		assert(attempts == 1 && upload_state.verified && upload_state.authorized);
		assert(!upload_state.count && !upload_state.persisted && !holds);
		transfer_kick();
		fire_timer();
		assert(!transfer_is_active() && attempts == 1);
		return 0;
	}
	if (!strcmp(mode, "backfill-start")) {
		assert(fread(grant, 1, sizeof(grant), stdin) == sizeof(grant));
		transfer_enqueue(MANUAL, 2, BYTES);
		assert(!upload_state.count);
		transfer_kick();
		fire_timer();
		assert(!transfer_is_active() && !attempts);
		configure(grant);
		/* One job from a previous version and a backlog with no jobs. */
		transfer_enqueue(AUTO, 2, BYTES);
		assert(upload_state.queued == 1);
		for (unsigned i = 0; i < 4; ++i) join_result[i] = -ENOENT;
		epoch = 0;
		/* The automatic wakeup must yield to recording, OTA, low power,
		 * an actual record press during indexing, and transient SD I/O. */
		recording = true;
		fire_timer();
		assert(!transfer_is_active() && !attempts && retry->due);
		recording = false;
		ota = true;
		fire_timer();
		assert(!transfer_is_active() && !attempts && retry->due);
		ota = false;
		allowed = false;
		fire_timer();
		assert(!transfer_is_active() && !attempts && retry->due);
		allowed = true;
		fire_timer();
		assert(transfer_is_active());
		transfer_preempt_for_recording();
		worker(PAUSED);
		assert(starts == 1 && !attempts && !holds);
		transfer_kick();
		fire_timer();
		fault = "readdir_error";
		worker(STORAGE_FAILURE);
		fault = "blocked-marker";
		assert(retry->due && upload_state.queued == 1);
		fire_timer();
		worker(AP_MISSING);
		assert(upload_state.queued == 7 && upload_state.count == 7);
		/* A card I/O failure does not increase the Wi-Fi delay. */
		assert(retry->due == 30000 && attempts == 1);
		fault = "";
		fire_timer();
		worker(AP_MISSING);
		assert(upload_state.queued == 8 && upload_state.count == 8 && retry->due == 60000);
		/* Restart as an already configured recorder that had the retired
		 * switch off and a manual job in LittleFS before the OTA. */
		char scope[33], path[64];
		struct upload_job queued;
		struct upload_config stored;
		assert(!upload_config_read(&stored) && stored.automatic);
		stored.automatic = false;
		assert(!upload_config_write(&stored));
		bin2hex(stored.grant + GRANT_SCOPE, 16, scope, sizeof(scope));
		snprintf(path, sizeof(path), "/lfs/q%s/00000", scope);
		assert(!upload_job_read(0, &queued) && !strcmp(queued.sid, AUTO));
		queued.automatic = false;
		assert(!upload_atomic_write(path, &queued, sizeof(queued)));
		mbedtls_platform_zeroize(&stored, sizeof(stored));
		return 0;
	}
	if (!strcmp(mode, "backfill-resume") || !strcmp(mode, "backfill-done")) {
		bool done = !strcmp(mode, "backfill-done");
		assert(upload_state.count == 8 && upload_state.queued == (done ? 0 : 8));
		epoch = 0;
		transfer_kick();
		fire_timer();
		worker(REASON_NONE);
		assert(upload_state.count == 8 && !upload_state.queued && !upload_state.cleaning);
		assert(attempts == (done ? 0 : 1));
		for (unsigned i = 0; i < 8; ++i) {
			struct upload_job archived;
			assert(!upload_job_read(i, &archived) && archived.automatic && archived.persisted);
		}
		assert(!holds && !transfer_is_active() && !upload_lock.held);
		return 0;
	}
#endif
	if (!strcmp(mode, "renew")) {
		uint8_t bundle[GRANT_SIZE + 32];
		struct upload_config prior, current;

		assert(fread(bundle, 1, sizeof(bundle), stdin) == sizeof(bundle));
		assert(!upload_config_read(&prior) && prior.grant[0] && prior.automatic);
		assert(!upload_owner_present(epoch));
		/* Same scope and server alone must not authorize a replacement. */
		bundle[GRANT_KEY] ^= 1;
		stage('R', bundle, sizeof(bundle), "control_denied");
		bundle[GRANT_KEY] ^= 1;
		bundle[GRANT_PORT] ^= 1;
		stage('R', bundle, sizeof(bundle), "control_denied");
		bundle[GRANT_PORT] ^= 1;
		bundle[GRANT_SCOPE] ^= 1;
		stage('R', bundle, sizeof(bundle), "control_denied");
		bundle[GRANT_SCOPE] ^= 1;
		assert(!upload_config_read(&current) && !memcmp(&current, &prior, sizeof(prior)));
		stage('R', bundle, sizeof(bundle), OK);
		assert(!upload_config_read(&current) && current.automatic && !current.flags);
		assert(!memcmp(current.grant, bundle, GRANT_SIZE));
		assert(upload_state.count == 2 && upload_state.queued == 2);
		assert(!upload_owner_present(epoch));
		stage('R', bundle, sizeof(bundle), "control_denied");
		command("UP", AT_CMD_TYPE_SET, "X", "control_denied");
		mbedtls_platform_zeroize(bundle, sizeof(bundle));
		puts("same account authenticated renewal, tamper and repeat rejected, queue kept PASS");
		return 0;
	}
#ifdef UPLOAD_LIVE
	if (!strncmp(mode, "relay-", 6)) {
		if (getenv("CLIP_TEST_LOCKED")) {
			assert(!strncmp(mode, "relay-empty-", 12));
			test_frames = 6517;
		}
		assert(getenv("CLIP_TEST_RELAY_FD"));
		phone_fd = atoi(getenv("CLIP_TEST_RELAY_FD"));
		assert(phone_fd >= 3);
		if (!strcmp(mode, "relay-resume") || !strcmp(mode, "relay-finish") || !strcmp(mode, "relay-empty-finish") ||
		    !strcmp(mode, "relay-cut")) {
			from_phone(20000);
			assert(upload_relay_offered());
		}
		if (strcmp(mode, "relay-wifi")) {
			for (int i = 0; i < 5; ++i) {
				join_result[i] = -ENOENT;
			}
		}
	}
	if (!strcmp(mode, "relay-setup")) {
		assert(fread(grant, 1, sizeof(grant), stdin) == sizeof(grant));
		confirm();
		stage('T', grant, GRANT_SIZE, OK);
		fire_timer();
		assert(!transfer_is_active() && !attempts);
		from_phone(20000);
		assert(upload_relay_offered() && retry->due == 350);
		fire_timer();
		worker(REASON_NONE);
		assert(!attempts && upload_state.authorized && !upload_state.joined);
		CHECK("UP", "\"relay_verified\":true");
		epoch++;
		CHECK("UP", "\"relay_ready\":false");
		CHECK("UP", "\"relay_verified\":false");
		assert(!transfer_live_enabled());
		return 0;
	}
	if (!strcmp(mode, "relay-link")) {
		CHECK("NET", "\"profiles\":[]");
		from_phone(20000);
		assert(!upload_relay_offered() && !transfer_live_enabled());
		transfer_enqueue(AUTO, 2, BYTES);
		assert(upload_state.queued == 1);
		fire_timer();
		assert(!transfer_is_active() && !attempts && !forwarded);
		command("UP", AT_CMD_TYPE_SET, "T", "control_denied");
		confirm();
		SET("UP", "T");
		worker(REASON_NONE);
		assert(!attempts && forwarded && upload_state.authorized && !upload_state.joined);
		assert(upload_state.queued == 1 && !upload_state.persisted && !upload_state.done);
		assert(!upload_owner_present(epoch));
		command("UP", AT_CMD_TYPE_SET, "T", "control_denied");
		CHECK("UP", "\"relay_ready\":false");
		return 0;
	}
	if (!strcmp(mode, "relay-preempt") || !strcmp(mode, "relay-cut") || !strcmp(mode, "relay-resume") ||
	    !strcmp(mode, "relay-wifi")) {
		const bool resume = !strcmp(mode, "relay-resume");
		const bool wifi = !strcmp(mode, "relay-wifi");
		const bool preempt = !strcmp(mode, "relay-preempt");
		if (preempt || wifi) {
			assert(fread(grant, 1, sizeof(grant), stdin) == sizeof(grant));
			configure(grant);
			transfer_enqueue(AUTO, 2, BYTES);
		}
		assert(upload_state.queued == 1);
		fire_timer();
		worker(resume || wifi ? REASON_NONE : preempt ? PAUSED : LINK_LOST);
		assert(!upload_state.relaying && attempts == 1);
		if (preempt) {
			assert(starts == 1 && checked_active_upload && !upload_state.persisted && upload_state.queued);
			puts("PASS recording control preempts BLE archive and retains queue");
		} else if (resume || wifi) {
			assert(upload_state.persisted && !upload_state.queued && !upload_state.cleaning);
			assert(wifi ? !forwarded : upload_state.resumed >= 65536);
			printf("PASS %s, new audio %u, reused %u\n",
			       mode, upload_state.new_bytes, upload_state.resumed);
		} else {
			assert(!epoch && !upload_state.persisted && upload_state.queued && retry->due);
			puts("PASS phone left during DTLS transfer, no local release");
		}
		return 0;
	}
	if (!strcmp(mode, "stream-finish") || !strcmp(mode, "relay-finish") || !strcmp(mode, "relay-empty-finish")) {
		assert(upload_state.queued == 1 && upload_state.count == 1);
		if (phone_fd < 0) {
			epoch = 0;
		}
		transfer_kick();
		fire_timer();
		worker(REASON_NONE);
		assert(upload_state.persisted && !upload_state.queued && !upload_state.cleaning);
		if (!strcmp(mode, "relay-empty-finish")) {
			assert(!attempts && forwarded);
			CHECK("NET", "\"profiles\":[]");
		}
		printf("Reused %u audio bytes, sent %u after stop\n",
		       upload_state.resumed, upload_state.new_bytes);
		assert(upload_state.resumed == test_frames * 82 && upload_state.new_bytes == 0);
		return 0;
	}
	if (!strcmp(mode, "stream") || !strcmp(mode, "relay-stream") || !strcmp(mode, "relay-empty-stream")) {
		assert(fread(grant, 1, sizeof(grant), stdin) == sizeof(grant));
		live_online(grant);
		mbedtls_platform_zeroize(grant, sizeof(grant));
		assert(!holds && !transfer_is_active() && !upload_lock.held);
		return 0;
	}
#endif
	if (!strcmp(mode, "prepare") || !strcmp(mode, "offline") || !strcmp(mode, "isolation") ||
	    !strcmp(mode, "wifi-retry")) {
		assert(fread(grant, 1, sizeof(grant), stdin) == sizeof(grant));
		if (!strcmp(mode, "isolation")) {
			isolation(grant);
		} else {
			transfer_enqueue(MANUAL, 2, BYTES); /* No grant yet. Leave it on the card. */
			assert(!upload_state.count);
			configure(grant);
			enqueue();
#ifndef QUEUE_TEST_110
			if (!strcmp(mode, "wifi-retry")) {
				wifi_retry();
			}
#endif
			if (!strcmp(mode, "offline")) {
#ifdef UPLOAD_LIVE
				live_offline(grant);
#endif
				no_network();
			}
		}
		mbedtls_platform_zeroize(grant, sizeof(grant));
	} else {
		online();
	}
	assert(!holds && !transfer_is_active() && !upload_lock.held);
	return 0;
}
