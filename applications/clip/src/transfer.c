/* SPDX-License-Identifier: Apache-2.0 */
/* Clip-initiated uploads. A live stream has no file source. Closed SD
 * sessions are queued at stop or recovered in the idle upload worker. */
#include "transfer.h"
#include "live_audio.h"
#include "upload_protocol.h"
#include "upload_service.h"
#include "upload_relay.h"
#include "upload_route.h"
#include "audio.h"
#include "battery.h"
#include "ble.h"
#include "clip.h"
#include "clip_event.h"
#include "config.h"
#include "display.h"
#include "storage.h"
#include "usb_cdc.h"
#include "wifi.h"
#include <errno.h>
#include <hal/nrf_ficr.h>
#include <mbedtls/memory_buffer_alloc.h>
#include <mbedtls/platform_util.h>
#include <stdio.h>
#include <stdlib.h>
#include <string.h>
#include <zephyr/fs/fs.h>
#include <zephyr/random/random.h>
#include <zephyr/sys/byteorder.h>

K_MUTEX_DEFINE(upload_lock);
static K_SEM_DEFINE(start_work, 0, 1);
static K_SEM_DEFINE(live_ready, 0, 1);
static struct live_capture capture;
static struct upload_live live;
static atomic_t want_live, link_open;
static unsigned live_backoff;
static atomic_t active, cancelled, reserved;
static bool record_next;
static enum upload_action requested;
static unsigned requested_index;
static uint8_t device_id[8];
static char directory[48];
static struct upload_dtls channel;
static struct cup_client client;
static bool queue_ready, scan_due, activate_due;
static uint16_t earliest;
static int64_t expires_at_ms;
struct upload_state upload_state = { .phase = "idle", .profile = -1 };

/* Under upload_lock, or in the worker while it has exclusive access. */
static bool pending_work(void)
{
	return queue_ready && (scan_due || activate_due || upload_state.queued || upload_state.cleaning);
}

const char *upload_reason_string(enum upload_reason reason)
{
	static const char *const names[] = {
		"", "no_profile", "wrong_password", "ap_not_found", "dhcp_failed",
		"wifi_failed", "server_unreachable", "server_identity", "authorization_required",
		"authorization_expired", "authorization_denied", "storage_error", "file_changed",
		"paused", "low_battery", "commit_failed", "link_lost", "no_memory", "busy",
		"queue_full", "live_denied", "cleanup_pending", "cleanup_pending"
	};

	return (unsigned)reason < ARRAY_SIZE(names) ? names[reason] : "invalid_state";
}

void transfer_device_id(char *out, size_t len)
{
	bin2hex(device_id, sizeof(device_id), out, len);
}

void upload_ipv4(const struct upload_config *cfg, char ip[16])
{
	const uint8_t *a = cfg->grant + GRANT_SERVER;

	snprintf(ip, 16, "%u.%u.%u.%u", a[0], a[1], a[2], a[3]);
}

static int job_path(unsigned i, char path[64])
{
	if (!directory[0] || i >= UINT16_MAX) {
		return -EINVAL;
	}
	snprintf(path, 64, "%s/%05u", directory, i);
	return 0;
}

static int store_job(unsigned i, const struct upload_job *job)
{
	char path[64];

	if (job_path(i, path)) {
		return -EINVAL;
	}
	return upload_atomic_write(path, job, sizeof(*job));
}

int upload_job_read(unsigned i, struct upload_job *job)
{
	char path[64];

	if (i >= upload_state.count || job_path(i, path) ||
	    upload_exact_read(path, job, sizeof(*job)) || job->version != 1 ||
	    job->sid[14] || strspn(job->sid, "0123456789") != 14 ||
	    !job->bytes || !job->files || job->files > 9999) {
		return -EIO;
	}
	/* Jobs written before automatic uploads became the default also drain. */
	job->automatic = true;
	return 0;
}

static int make_dir(const struct upload_config *cfg, char path[48])
{
	char scope[33];

	path[0] = '\0';
	if (!cfg->grant[0]) {
		return 0;
	}
	bin2hex(cfg->grant + GRANT_SCOPE, 16, scope, sizeof(scope));
	snprintf(path, 48, "/lfs/q%s", scope);
	int rc = fs_mkdir(path);

	return rc == -EEXIST ? 0 : rc;
}

/* Power loss may leave a .tmp but cannot expose a partial entry. */
static int select_queue(const char *path)
{
	struct fs_dir_t dir;
	struct fs_dirent entry;
	int rc;

	memset(&upload_state, 0, sizeof(upload_state));
	upload_state.phase = "idle";
	upload_state.profile = -1;
	queue_ready = scan_due = activate_due = false;
	earliest = UINT16_MAX;
	strcpy(directory, path);
	if (!path[0]) {
		return 0;
	}
	fs_dir_t_init(&dir);
	rc = fs_opendir(&dir, path);
	if (rc) {
		return rc;
	}
	while (!(rc = fs_readdir(&dir, &entry)) && entry.name[0]) {
		if (entry.type != FS_DIR_ENTRY_FILE || strlen(entry.name) != 5 ||
		    strspn(entry.name, "0123456789") != 5) {
			continue;
		}
		unsigned i = strtoul(entry.name, NULL, 10);

		if (i < UINT16_MAX) {
			upload_state.count = MAX(i + 1, upload_state.count);
		}
	}
	fs_closedir(&dir);
	for (unsigned i = 0; !rc && i < upload_state.count; i++) {
		struct upload_job job;

		rc = upload_job_read(i, &job);
		if (!rc && (!job.persisted || upload_needs_cleanup(&job))) {
			if (job.persisted) {
				upload_state.cleaning++;
			} else {
				upload_state.queued++;
			}
			earliest = MIN(i, earliest);
		}
	}
	queue_ready = scan_due = rc == 0;
	return rc;
}

int upload_change_config(struct upload_config *cfg, bool replace)
{
	char path[48];
	int rc;

	if (transfer_is_active()) {
		return -EBUSY;
	}
	if (replace) {
		rc = make_dir(cfg, path);
		if (rc) {
			return rc;
		}
	}
	rc = upload_config_write(cfg);
	if (!rc && replace) {
		memset(&live, 0, sizeof(live));
		atomic_clear(&capture.captured);
		expires_at_ms = cfg->grant[0] ? k_uptime_get() + (int64_t)(sys_get_be32(cfg->grant + GRANT_EXPIRES) - sys_get_be32(cfg->grant + GRANT_ISSUED)) * 1000 : 0;
		if (strcmp(path, directory) || (!queue_ready && *path)) {
			if (select_queue(path)) {
				upload_state.reason = STORAGE_FAILURE;
			}
		}
		scan_due = activate_due = queue_ready && cfg->grant[0];
		upload_state.verified = false;
		upload_state.authorized = false;
	}
	if (!rc) {
		memset(upload_state.failures, 0, sizeof(upload_state.failures));
	}
	return rc;
}

/* Re-verify the new name without extending the installed credential's
 * lifetime or rebuilding its queue, receipts and live state. */
int upload_change_route(struct upload_config *cfg)
{
	int rc = upload_change_config(cfg, false);

	if (!rc) {
		upload_state.verified = false;
		upload_state.authorized = false;
		activate_due = queue_ready && cfg->automatic;
	}
	return rc;
}

/* The SD-side random tag prevents a card swap or session identifier reuse
 * from uploading an unrelated historical recording with the same name. */
static int marker_path(const char *sid, char *path)
{
	if (storage_build_marks_path(sid, path, 96)) {
		return -EINVAL;
	}
	strcpy(strrchr(path, '/') + 1, "clip.tag");
	return 0;
}

/* Bind the scope and job index to the SD marker when creating a job.
 * Discovery never issues a new cleanup ticket for an existing job. */
static int ticket_path(unsigned index, char path[64])
{
	if (job_path(index, path)) {
		return -EINVAL;
	}
	strcat(path, ".mv");
	return 0;
}

static bool ticket_matches(unsigned index, const struct upload_job *job)
{
	char ticket[64];
	uint8_t tag[sizeof(job->tag)];

	return !ticket_path(index, ticket) && !upload_exact_read(ticket, tag, sizeof(tag)) &&
	       !memcmp(tag, job->tag, sizeof(tag));
}

/* The recorder owns the card while closing. The worker owns it while
 * scanning. In either case publish a queue entry only after both the SD
 * marker and its local cleanup ticket are durable. An interrupted append
 * can be retried without making a second job or losing a recording. */
static enum upload_reason append_session(const char *sid, uint16_t files, uint32_t bytes)
{
	struct upload_job job = {
		.version = 1, .automatic = true, .bytes = bytes, .files = files
	};
	char marker[96], ticket[64];
	unsigned index = upload_state.count;

	if (index == UINT16_MAX) {
		return QUEUE_FULL;
	}
	if (!queue_ready || marker_path(sid, marker) || ticket_path(index, ticket)) {
		return STORAGE_FAILURE;
	}
	memcpy(job.sid, sid, sizeof(job.sid));
	int rc = upload_exact_read(marker, job.tag, sizeof(job.tag));

	if (rc == -ENOENT) {
		rc = sys_csrand_get(job.tag, sizeof(job.tag));
		if (!rc) {
			rc = upload_atomic_write(marker, job.tag, sizeof(job.tag));
		}
	}
	if (rc || upload_atomic_write(ticket, job.tag, sizeof(job.tag)) || store_job(index, &job)) {
		return STORAGE_FAILURE;
	}
	earliest = MIN(earliest, index);
	upload_state.count++;
	upload_state.queued++;
	return REASON_NONE;
}

void transfer_enqueue(const char *sid, uint32_t files, uint32_t bytes)
{
	if (!sid || strlen(sid) != 14 || !bytes || !files || files > 9999) {
		return;
	}
	k_mutex_lock(&upload_lock, K_FOREVER);
	if (*directory && queue_ready) {
		enum upload_reason error = append_session(sid, files, bytes);

		if (error) {
			upload_state.reason = error;
			scan_due = true;
		}
		/* A slow SD close may finish after the STOP event's wakeup. */
		transfer_kick();
	}
	k_mutex_unlock(&upload_lock);
}

/* Reconcile the card with the selected destination, not the legacy
 * "synced" counter. Only read jobs that predate the scan. Pages have a
 * strictly descending cursor, so new entries cannot occur twice.
 * Existing jobs (including cleanup in progress) always own their tags.
 * A missing ticket or a changed card must never be repaired by guessing. */
static enum upload_reason collect_sessions(enum upload_reason *deferred)
{
	char ids[STORAGE_SESSION_PAGE_MAX][16], before[16] = {0};
	const unsigned known = upload_state.count;

	for (;;) {
		int n = storage_session_page(before, ids, ARRAY_SIZE(ids));

		if (n == -ENOENT || !n) {
			return REASON_NONE;
		}
		if (n < 0) {
			return transfer_cancelled() ? PAUSED : STORAGE_FAILURE;
		}
		memcpy(before, ids[n - 1], sizeof(before));
		for (unsigned i = 0; i < known; ++i) {
			struct upload_job job;

			if (transfer_cancelled()) {
				return PAUSED;
			}
			if (upload_job_read(i, &job)) {
				return STORAGE_FAILURE;
			}
			for (int j = 0; j < n; ++j) {
				if (!strcmp(job.sid, ids[j])) {
					ids[j][0] = '\0';
					break;
				}
			}
		}
		for (int j = 0; j < n; ++j) {
			struct storage_session_info info;

			if (transfer_cancelled()) {
				return PAUSED;
			}
			if (!ids[j][0]) {
				continue;
			}
			if (storage_inspect_session(ids[j], &info)) {
				if (transfer_cancelled()) {
					return PAUSED;
				}
				/* One unreadable entry must not block the other sessions.
				 * Retry the scan after draining the healthy jobs. */
				*deferred = STORAGE_FAILURE;
				continue;
			}
			if (!info.upload_ready) {
				continue;
			}
			k_mutex_lock(&upload_lock, K_FOREVER);
			enum upload_reason error = transfer_cancelled() ? PAUSED :
				append_session(ids[j], info.file_count, info.total_bytes);
			k_mutex_unlock(&upload_lock);
			if (error == STORAGE_FAILURE) {
				*deferred = error;
			} else if (error) {
				return error;
			}
		}
		if ((unsigned)n < ARRAY_SIZE(ids)) {
			return REASON_NONE;
		}
	}
}

static enum upload_reason check_card(enum upload_reason *deferred)
{
	k_mutex_lock(&upload_lock, K_FOREVER);
	upload_state.phase = "indexing";
	k_mutex_unlock(&upload_lock);
	storage_card_hold();
	enum upload_reason result = storage_ensure_mounted() ? STORAGE_FAILURE :
		collect_sessions(deferred);
	storage_card_release();
	if (!result && !*deferred) {
		k_mutex_lock(&upload_lock, K_FOREVER);
		scan_due = false;
		k_mutex_unlock(&upload_lock);
	}
	return result;
}

bool transfer_is_active(void)
{
	return atomic_get(&active);
}

bool transfer_window_active(void)
{
	return transfer_is_active();
}

bool transfer_cancelled(void)
{
	return atomic_get(&cancelled) || clip_event_ota_in_progress() || !battery_wifi_allowed();
}

int transfer_cancel(void)
{
	atomic_clear(&want_live);
	atomic_set(&cancelled, 1);
	if (atomic_get(&link_open)) {
		k_sem_give(&live_ready);
	}
	return 0;
}

int transfer_get_current_session(char *sid, size_t len, char *file, size_t file_len)
{
	int rc = -ENOENT;

	k_mutex_lock(&upload_lock, K_FOREVER);
	if (sid && len >= 15 && transfer_is_active() && upload_state.session[0]) {
		memcpy(sid, upload_state.session, 15);
		if (file && file_len) {
			*file = 0;
		}
		rc = 0;
	}
	k_mutex_unlock(&upload_lock);
	return rc;
}

bool upload_can_edit_wifi(void)
{
	return !atomic_get(&reserved) && !clip_event_ota_in_progress() &&
	       !usb_cdc_is_enabled() && !clip_data_reset_pending();
}

bool upload_is_busy(void)
{
	return !upload_can_edit_wifi() || transfer_is_active() || audio_is_recording() ||
	       audio_start_pending() || clip_event_get_state() != CLIP_STATE_IDLE ||
	       wifi_ops_busy() || wifi_ap_is_running();
}

bool transfer_claim_idle(void)
{
	k_mutex_lock(&upload_lock, K_FOREVER);
	bool available = !upload_is_busy();

	if (available) {
		atomic_set(&reserved, 1);
	}
	k_mutex_unlock(&upload_lock);
	return available;
}

void transfer_release_idle(void)
{
	atomic_clear(&reserved);
}

/* Caller holds the reset interlock until reboot. Fail closed before
 * changing ownership: clearing a bond must never leave unattended uploads
 * enabled for the previous owner's grant. No recording is touched here. */
int transfer_reset_config(void)
{
	struct upload_config empty = { .version = 1 };

	k_mutex_lock(&upload_lock, K_FOREVER);
	int rc = upload_change_config(&empty, true);

	k_mutex_unlock(&upload_lock);
	return rc;
}

/* The 1.0 RTC is local civil time. Only an authenticated server supplies UTC.
 * Elapsed uptime since an authenticated HELLO is an additional early stop.
 * Across a cold boot the server always enforces the absolute expiry. */
bool upload_expired(const struct upload_config *cfg)
{
	return cfg->grant[0] && expires_at_ms && k_uptime_get() >= expires_at_ms;
}

static void schedule_auto(struct k_work *work);
static K_WORK_DELAYABLE_DEFINE(retry_work, schedule_auto);
static unsigned retry_seconds = 10;

/* Association failures share one monotonic deadline across live and archive
 * uploads. STOP, a new file and an already queued callback are wakeups, not
 * permission to start another scan. Only the worker touches the radio. */
static const uint16_t wifi_delays_s[] = {30, 60, 120, 180, 240, 300};
static unsigned wifi_step, next_profile;
static int64_t wifi_retry_at;
static bool tried_relay;
/* Protected by upload_lock. An old slot can now have a different SSID or
 * password. Never attribute an in-flight result to the edited list. */
static bool profiles_edited;

static unsigned wifi_backoff(void)
{
	unsigned seconds = wifi_delays_s[wifi_step];

	wifi_retry_at = k_uptime_get() + seconds * 1000;
	if (wifi_step + 1 < ARRAY_SIZE(wifi_delays_s)) {
		wifi_step++;
	}
	return seconds;
}

/* Called on a new authenticated offer, never on its keepalive. Wake pending
 * work without bypassing an active credentials editor or a Wi-Fi deadline. */
void transfer_relay_available(void)
{
	if (!transfer_is_active()) {
		k_work_reschedule(&retry_work, K_MSEC(350));
	}
}

static bool wifi_failure(enum upload_reason reason)
{
	return reason == AP_MISSING || reason == BAD_PASSWORD || reason == DHCP_FAILED ||
	       reason == NETWORK_FAILED || reason == LINK_LOST;
}

static void wifi_retry_reset(unsigned first)
{
	wifi_step = 0;
	wifi_retry_at = 0;
	next_profile = first;
}

void upload_profiles_changed(unsigned first)
{
	profiles_edited = transfer_is_active();
	wifi_retry_reset(first);
	/* An active upload owns its next wake. A failed old association will
	 * schedule the new profile promptly when that worker exits. */
	if ((!profiles_edited || !strcmp(upload_state.phase, "listing")) &&
	    (pending_work() || atomic_get(&want_live))) {
		k_work_reschedule(&retry_work, K_SECONDS(2));
	}
}

static bool defer_wifi(void)
{
	int64_t until = upload_wifi_edit_until();
	/* A sleeping phone can wake for a transfer during Wi-Fi backoff.
	 * run_once still observes the radio deadline before associating. */
	if (!upload_relay_offered()) {
		until = MAX(wifi_retry_at, until);
	}
	int64_t remaining = until - k_uptime_get();

	if (remaining <= 0) {
		return false;
	}
	k_work_reschedule(&retry_work, K_MSEC(remaining));
	return true;
}

bool upload_wifi_probe(void)
{
	const char *phase = upload_state.phase;

	return transfer_is_active() && requested == AUTO_PENDING && !record_next &&
	       !upload_state.joined && !upload_state.relaying && !wifi_is_sta_connected() &&
	       (!strcmp(phase, "starting") || !strcmp(phase, "indexing") ||
		!strcmp(phase, "joining"));
}

void upload_yield_wifi(void)
{
	if (!upload_wifi_probe()) {
		return;
	}
	/* The phone may have opened its editor before an automatic join
	 * started. Stop only that join. The worker owns teardown, and no
	 * upload lock may be held while it completes. */
	transfer_cancel();
	k_mutex_unlock(&upload_lock);
	for (unsigned n = 0; n < 200 && transfer_is_active(); ++n) {
		k_sleep(K_MSEC(20));
	}
	k_mutex_lock(&upload_lock, K_FOREVER);
	if (pending_work() && !record_next) {
		/* Covers a failed edit or a disconnected phone. */
		k_work_reschedule(&retry_work, K_SECONDS(wifi_delays_s[0]));
	}
}

/* The caller holds upload_lock. A connection test or a failed join must
 * not inherit the preceding upload's byte count, speed or timing. */
static void clear_file_metrics(void)
{
	upload_state.first_ms = upload_state.last_ms = 0;
	upload_state.stable_ms = upload_state.elapsed_ms = 0;
	upload_state.read_ms = upload_state.hash_ms = upload_state.send_ms = 0;
	upload_state.rtt_us = upload_state.sent = upload_state.retransmits = 0;
	upload_state.new_bytes = 0;
	upload_state.wait_ms = upload_state.resumed = upload_state.sd_kib_s = 0;
	upload_state.backpressure = upload_state.timeouts = 0;
}

int upload_request(enum upload_action action, unsigned index)
{
	struct upload_config cfg;
	int rc = 0;

	if (upload_is_busy()) {
		return -EBUSY;
	}
	if (upload_config_read(&cfg)) {
		return -EIO;
	}
	if (action == AUTO_PENDING && (!pending_work() || !cfg.automatic)) {
		goto done;
	}
	if (action != JOIN_ONLY && (!cfg.grant[0] || !queue_ready || upload_expired(&cfg))) {
		rc = !cfg.grant[0] ? -EACCES : (!queue_ready ? -EIO : -ETIME);
		goto done;
	}
	if (action == MANUAL_ONE) {
		struct upload_job job;

		if (upload_job_read(index, &job) || (job.persisted && !upload_needs_cleanup(&job))) {
			rc = -ENOENT;
			goto done;
		}
	}
	if (action == MANUAL_ALL && !upload_state.queued && !upload_state.cleaning) {
		rc = -ENOENT;
		goto done;
	}
	if ((action == JOIN_ONLY && index >= cfg.count) ||
	    (action == CHECK_LINK && !upload_relay_matches(cfg.grant, true)) ||
	    (action != CHECK_LINK && !cfg.count && !upload_relay_can_request(cfg.grant))) {
		upload_state.reason = NO_PROFILE;
		rc = -ENETDOWN;
		goto done;
	}
	if (!battery_wifi_allowed()) {
		upload_state.reason = LOW_BATTERY;
		rc = -EAGAIN;
		goto done;
	}
	requested = action;
	profiles_edited = false;
	requested_index = action == AUTO_PENDING && next_profile < cfg.count ?
			  next_profile : index;
	atomic_clear(&cancelled);
	atomic_set(&active, 1);
	upload_state.phase = "starting";
	upload_state.session[0] = '\0';
	upload_state.reason = REASON_NONE;
	upload_state.join_ms = upload_state.handshake_ms = 0;
	upload_state.band_mhz = upload_state.channel = 0;
	upload_state.rssi = 0;
	upload_state.profile = -1;
	clear_file_metrics();
	memset(upload_state.failures, 0, sizeof(upload_state.failures));
	upload_state.joined = upload_state.persisted = false;
	upload_state.done = upload_state.total = upload_state.bps = 0;
	if (action != JOIN_ONLY && !(action == AUTO_PENDING && scan_due)) {
		upload_state.verified = upload_state.authorized = false;
	}
	k_sem_give(&start_work);
done:
	mbedtls_platform_zeroize(&cfg, sizeof(cfg));
	return rc;
}

void upload_live_snapshot(struct upload_live *result)
{
	*result = live;
	result->captured = atomic_get(&capture.captured);
	result->streaming = atomic_get(&link_open) && result->confirmed &&
		(uint32_t)(k_uptime_get_32() - result->last_ms) <= 3500;
}

bool transfer_live_enabled(void)
{
	struct upload_config cfg;
	bool ok;

	k_mutex_lock(&upload_lock, K_FOREVER);
	ok = !upload_config_read(&cfg) && upload_live_configured(&cfg) &&
	     (cfg.count || upload_relay_can_request(cfg.grant)) && queue_ready && !upload_expired(&cfg) &&
	     battery_wifi_allowed() && !clip_event_ota_in_progress();
	mbedtls_platform_zeroize(&cfg, sizeof(cfg));
	k_mutex_unlock(&upload_lock);
	return ok;
}

/* Only an already admitted, recording audio thread can set want_live.
 * No AT action can bypass upload_is_busy and reach this path. */
static void request_live(void)
{
	if (!atomic_get(&want_live) || transfer_is_active() || !audio_is_recording() ||
	    clip_event_ota_in_progress() || !battery_wifi_allowed() || usb_cdc_is_enabled() ||
	    defer_wifi()) {
		return;
	}
	requested = LIVE_AUDIO;
	profiles_edited = false;
	requested_index = next_profile;
	atomic_clear(&cancelled);
	atomic_set(&active, 1);
	upload_state.phase = "joining";
	upload_state.reason = REASON_NONE;
	upload_state.join_ms = upload_state.handshake_ms = 0;
	upload_state.band_mhz = upload_state.channel = 0;
	upload_state.rssi = 0;
	upload_state.profile = -1;
	upload_state.joined = upload_state.verified = upload_state.authorized = false;
	upload_state.persisted = false;
	upload_state.done = upload_state.total = upload_state.bps = 0;
	memset(upload_state.failures, 0, sizeof(upload_state.failures));
	memcpy(upload_state.session, live.sid, sizeof(live.sid));
	clear_file_metrics();
	k_sem_give(&start_work);
}

void transfer_live_begin(const char *sid, bool resume)
{
	k_mutex_lock(&upload_lock, K_FOREVER);
	k_work_cancel_delayable(&retry_work);
	if (!resume) {
		/* New recordings are admitted only after all prior radio work exits. */
		memset(&capture, 0, sizeof(capture));
		memset(&live, 0, sizeof(live));
		memcpy(live.sid, sid, 14);
		live.started_ms = k_uptime_get_32();
	}
	live_backoff = 10;
	live.recording = true;
	atomic_set(&want_live, 1);
	request_live();
	k_mutex_unlock(&upload_lock);
}

void transfer_live_frame(const uint8_t *packet, size_t n)
{
	if (live_capture_push(&capture, packet, n) && atomic_get(&link_open)) {
		k_sem_give(&live_ready);
	}
}

void transfer_live_end(bool final)
{
	k_mutex_lock(&upload_lock, K_FOREVER);
	k_work_cancel_delayable(&retry_work);
	(void)live_capture_flush(&capture);
	atomic_clear(&want_live);
	live.recording = false;
	if (transfer_is_active() && requested == LIVE_AUDIO) {
		/* A ready connection may flush the tail. Never delay a local stop
		 * for an association, handshake or network acknowledgment. */
		if (!atomic_get(&link_open)) {
			transfer_cancel();
		}
		k_sem_give(&live_ready);
	} else {
		live_burst_release(live_capture_take(&capture));
	}
	if (!final && !live.reason) {
		live.reason = PAUSED;
	}
	k_mutex_unlock(&upload_lock);
}

static void schedule_auto(struct k_work *work)
{
	k_mutex_lock(&upload_lock, K_FOREVER);
	if (atomic_get(&want_live)) {
		request_live();
	} else if (pending_work() && transfer_is_active() &&
		   upload_state.phase && !strcmp(upload_state.phase, "listing")) {
		/* The original backoff has now elapsed. Don't lose this wakeup
		 * if an owner is inspecting the SD card. */
		k_work_reschedule(&retry_work, K_SECONDS(2));
	} else if (pending_work() && !transfer_is_active() && !defer_wifi()) {
		int rc = upload_request(AUTO_PENDING, 0);

		/* Finishing a local operation can briefly hold the card at stop.
		 * No Wi-Fi attempt was made. Preserve radio and battery backoff. */
		if (rc == -EBUSY && !audio_is_recording() && !clip_event_ota_in_progress() &&
		    !usb_cdc_is_enabled() && !clip_data_reset_pending()) {
			k_work_reschedule(&retry_work, K_SECONDS(2));
		} else if (rc == -EAGAIN || rc == -EBUSY) {
			k_work_reschedule(&retry_work, K_SECONDS(30));
		}
	}
	k_mutex_unlock(&upload_lock);
}

void transfer_kick(void)
{
	/* Do not move an existing retry when new recordings arrive. */
	k_work_schedule(&retry_work, K_SECONDS(2));
}

void transfer_preempt_for_recording(void)
{
	k_mutex_lock(&upload_lock, K_FOREVER);
	k_work_cancel_delayable(&retry_work);
	if (transfer_is_active()) {
		record_next = true;
		transfer_cancel();
	} else {
		clip_post_event(CLIP_EVENT_START);
	}
	k_mutex_unlock(&upload_lock);
}

bool transfer_catalog_cancelled(void)
{
	return atomic_get(&cancelled) || clip_event_ota_in_progress();
}

/* At most four summaries following an explicit request. The response
 * does not contain names, bookmarks, paths, digests or any audio. */
static int catalog_page(const char *before, char *out, size_t size)
{
	char ids[5][16];
	int count = storage_session_page(before, ids, ARRAY_SIZE(ids));

	if (count < 0) {
		return count;
	}
	int n = snprintf(out, size, "{\"ok\":true,\"data\":{\"sessions\":[");
	for (int i = 0; i < MIN(count, 4); ++i) {
		struct storage_session_info info;

		if (transfer_catalog_cancelled()) {
			return -EBUSY;
		}
		if (n <= 0 || (size_t)n >= size || storage_inspect_session(ids[i], &info)) {
			return -EIO;
		}
		n += snprintf(out + n, size - n,
			      "%s{\"session\":\"%s\",\"duration\":%u,\"files\":%u}",
			      i ? "," : "", ids[i], info.duration_sec, info.file_count);
	}
	if (n <= 0 || (size_t)n >= size) {
		return -EIO;
	}
	return n + snprintf(out + n, size - n, "],\"more\":%s}}", count > 4 ? "true" : "false");
}

static int run_inspection(const char *before, char *result, size_t length)
{
	/* Use the same cancellation/priority gate as a user-requested scan.
	 * Never wait for card or radio I/O under the upload mutex. */
	k_mutex_lock(&upload_lock, K_FOREVER);
	if (!before) {
		upload_yield_wifi();
	}
	if (upload_is_busy()) {
		k_mutex_unlock(&upload_lock);
		return -EBUSY;
	}
	atomic_clear(&cancelled);
	atomic_set(&active, 1);
	const char *previous_phase = upload_state.phase;
	upload_state.phase = before ? "listing" : "scanning";
	k_mutex_unlock(&upload_lock);

	int rc;

	if (before) {
		storage_card_hold();
		rc = storage_ensure_mounted() ? -EIO : catalog_page(before, result, length);
		storage_card_release();
	} else {
		rc = wifi_scan_networks(result, length);
	}

	k_mutex_lock(&upload_lock, K_FOREVER);
	atomic_clear(&active);
	upload_state.phase = before ? previous_phase : "idle";
	if (record_next) {
		record_next = false;
		if (clip_post_event(CLIP_EVENT_START)) {
			display_post_error("Cannot Record", "Try Again");
		}
	} else if (!before && pending_work()) {
		transfer_kick();
	}
	k_mutex_unlock(&upload_lock);
	return rc;
}

int transfer_scan(char *result, size_t length)
{
	return run_inspection(NULL, result, length);
}

int transfer_catalog(const char *before, char *result, size_t length)
{
	return run_inspection(before, result, length);
}

int transfer_stop_for_recording(void)
{
	k_work_cancel_delayable(&retry_work);
	if (transfer_is_active()) {
		transfer_cancel();
		for (unsigned n = 0; n < 100 && transfer_is_active(); n++) {
			k_sleep(K_MSEC(50));
		}
	}
	return transfer_is_active() ? -EBUSY : 0;
}

static int dispatch(enum clip_event event)
{
	struct clip_event_result_info info = {0};
	int rc = clip_post_event_sync(event, &info);

	return rc ? rc : (info.result == CLIP_EVENT_OK ? 0 : -EBUSY);
}

static void disconnect_wifi(bool realtime)
{
	/* Do not start the next profile until teardown has completed. */
	wifi_wait_ops_done(K_FOREVER);
	if (realtime) {
		/* This association never owns the recording state machine. */
		if (!wifi_request_async(false)) {
			wifi_wait_ops_done(K_FOREVER);
		}
	} else if (wifi_ap_is_running() || clip_event_get_state() == CLIP_STATE_WIFI_SYNC) {
		(void)dispatch(CLIP_EVENT_WIFI_OFF);
		wifi_wait_ops_done(K_FOREVER);
	}
	wifi_select_profile(NULL);
}

static enum upload_reason join_network(const struct upload_profile *p, unsigned index, bool realtime)
{
	int rc;

	k_mutex_lock(&upload_lock, K_FOREVER);
	upload_state.phase = "joining";
	if (!profiles_edited) {
		upload_state.profile = index;
	}
	k_mutex_unlock(&upload_lock);
	if (transfer_cancelled()) {
		return PAUSED;
	}
	if (!upload_profile_joinable(p)) {
		return BAD_PASSWORD;
	}
	wifi_select_profile(p);
	rc = realtime ? wifi_request_async(true) : dispatch(CLIP_EVENT_WIFI_ON);
	if (!rc) {
		rc = wifi_wait_ops_done(K_FOREVER);
	}
	wifi_select_profile(NULL);
	if (transfer_cancelled()) {
		return PAUSED;
	}
	if (!rc && wifi_is_sta_connected()) {
		return REASON_NONE;
	}
	switch (rc) {
	case -EACCES:
		return BAD_PASSWORD;
	case -ENOENT:
		return AP_MISSING;
	case -EADDRNOTAVAIL:
		return DHCP_FAILED;
	case -EBUSY:
		return BUSY;
	default:
		return NETWORK_FAILED;
	}
}

static bool path_connected(void)
{
	return upload_state.relaying ? upload_relay_connected() : wifi_is_sta_connected();
}

static bool interrupted(void)
{
	return transfer_cancelled() || !path_connected();
}

static enum upload_reason protocol_error(int rc)
{
	if (transfer_cancelled()) {
		return PAUSED;
	}
	if (!path_connected()) {
		return LINK_LOST;
	}
	switch (rc) {
	case -ETIME:
		return AUTH_EXPIRED;
	case -EACCES:
		return AUTH_DENIED;
	case -ETIMEDOUT:
	case -ENETUNREACH:
		return SERVER_UNREACHABLE;
	case -ENOMEM:
		return NO_MEMORY;
	case -EEXIST:
	case -EBADMSG:
		return FILE_CHANGED;
	default:
		return RECEIPT_FAILED;
	}
}

static enum upload_reason authenticate(const struct upload_config *cfg)
{
	char host[16], handle[33];
	/* A subsequent BLE connection must prove its own route to the server. */
	const uint32_t relay_epoch = upload_state.relaying ? ble_control_epoch() : 0;
	const uint8_t *g = cfg->grant;
	uint32_t now = 0, expires = sys_get_be32(g + GRANT_EXPIRES);
	uint32_t then = k_uptime_get_32();
	uint16_t port = sys_get_be16(g + GRANT_PORT);
	int rc;

	k_mutex_lock(&upload_lock, K_FOREVER);
	upload_state.phase = "handshake";
	k_mutex_unlock(&upload_lock);
	bin2hex(g + GRANT_HANDLE, 16, handle, sizeof(handle));
	static const struct upload_datagrams phone = {
		.send = upload_relay_send, .receive = upload_relay_receive,
	};
	const char *name = upload_route_name(cfg);
	if (!name) {
		upload_ipv4(cfg, host);
	}
	rc = upload_dtls_open_on(&channel, name ? name : host, port, handle, g + GRANT_KEY, interrupted,
				 upload_state.relaying ? &phone : NULL);
	if (rc) {
		/* A Wi-Fi DNS failure can use the already authorized phone path.
		 * A failed DTLS identity check never permits such a fallback. */
		if (rc == -EADDRNOTAVAIL && !upload_state.relaying) {
			return NETWORK_FAILED;
		}
		return rc == -EACCES ? SERVER_IDENTITY : protocol_error(rc);
	}
	k_mutex_lock(&upload_lock, K_FOREVER);
	upload_state.handshake_ms = k_uptime_get_32() - then;
	upload_state.verified = true;
	upload_state.phase = "authorizing";
	k_mutex_unlock(&upload_lock);

	rc = cup_hello(&client, &channel, device_id, g + GRANT_SCOPE,
		       CONFIG_CLIP_UPLOAD_PAYLOAD, upload_state.relaying ? 3 : CONFIG_CLIP_UPLOAD_WINDOW,
		       CONFIG_CLIP_UPLOAD_INTERVAL_US, &now);
	if (rc || now < sys_get_be32(g + GRANT_ISSUED) || now >= expires) {
		upload_dtls_close(&channel);
		return rc ? protocol_error(rc) : AUTH_EXPIRED;
	}
	k_mutex_lock(&upload_lock, K_FOREVER);
	expires_at_ms = k_uptime_get() + (int64_t)(expires - now) * 1000;
	upload_state.authorized = true;
	upload_state.relay_epoch = relay_epoch;
	activate_due = false;
	k_mutex_unlock(&upload_lock);
	return REASON_NONE;
}

struct reader {
	struct fs_file_t file;
	uint32_t offset, base, started, initial;
	bool io_failed;
};

static int read_at(void *ctx, uint32_t offset, uint8_t *dst, size_t len)
{
	struct reader *r = ctx;

	if ((r->offset != offset && fs_seek(&r->file, offset, FS_SEEK_SET)) ||
	    fs_read(&r->file, dst, len) != (ssize_t)len) {
		r->io_failed = true;
		return -EIO;
	}
	r->offset = offset + len;
	return 0;
}

/* ACKed bytes are advisory progress, not a persisted receipt. */
static void progress(void *ctx, uint32_t bytes)
{
	struct reader *r = ctx;
	uint32_t now = k_uptime_get_32();

	if (!upload_state.relaying) {
		wifi_activity_touch();
	}
	if (!r->started) {
		r->started = now;
		r->initial = bytes;
	}
	k_mutex_lock(&upload_lock, K_FOREVER);
	upload_state.done = r->base + bytes;
	if (now != r->started && bytes >= r->initial) {
		upload_state.bps = (uint64_t)(bytes - r->initial) * 8000 / (now - r->started);
	}
	k_mutex_unlock(&upload_lock);
}

static enum upload_reason send_file(const struct upload_job *job, uint16_t index,
				    uint32_t *audio_bytes, bool *marks, bool release)
{
	struct fs_dirent entry;
	struct reader reader = { .base = release ? 0 : *audio_bytes };
	char path[STORAGE_PATH_MAX];
	bool audio = index && index != CUP_MARKS;
	int rc;

	if (interrupted()) {
		return protocol_error(-ECANCELED);
	}
	if (audio) {
		rc = storage_build_chunk_path(job->sid, index, path, sizeof(path));
	} else if (index == CUP_MARKS) {
		rc = storage_build_marks_path(job->sid, path, sizeof(path));
	} else {
		rc = storage_build_session_metadata_path(job->sid, path, sizeof(path));
	}
	if (rc) {
		return STORAGE_FAILURE;
	}
	rc = fs_stat(path, &entry);
	if (release && rc == -ENOENT) {
		return REASON_NONE; /* already unlinked before a power cut */
	}
	if (!release && index == CUP_MARKS && (rc == -ENOENT || (!rc && !entry.size))) {
		return REASON_NONE;
	}
	if (rc || entry.type != FS_DIR_ENTRY_FILE || !entry.size ||
	    (audio && !release && entry.size > job->bytes - *audio_bytes)) {
		return FILE_CHANGED;
	}
	fs_file_t_init(&reader.file);
	if (fs_open(&reader.file, path, FS_O_READ)) {
		return STORAGE_FAILURE;
	}
	struct cup_source source = {
		.read_at = read_at,
		.progress = audio && !release ? progress : NULL,
		.ctx = &reader,
		.size = entry.size
	};

	rc = release ? cup_verify_stored(&client, job->sid, index, &source) :
		       cup_upload(&client, job->sid, index, &source);
	if (fs_close(&reader.file) || reader.io_failed) {
		return STORAGE_FAILURE;
	}
	if (rc) {
		return protocol_error(rc);
	}
	if (release) {
		/* A removable card may disappear even while held by the worker.
		 * Re-check the per-session tag immediately before each unlink. */
		char marker[96];
		uint8_t tag[sizeof(job->tag)];

		if (marker_path(job->sid, marker) || upload_exact_read(marker, tag, sizeof(tag)) ||
		    memcmp(tag, job->tag, sizeof(tag))) {
			return FILE_CHANGED;
		}
		if (interrupted()) {
			return protocol_error(-ECANCELED);
		}
		return fs_unlink(path) ? STORAGE_FAILURE : REASON_NONE;
	}
	if (audio) {
		progress(&reader, entry.size);
		*audio_bytes += entry.size;
	} else if (index == CUP_MARKS) {
		*marks = true;
	}
	return REASON_NONE;
}

static enum upload_reason send_session(const struct upload_job *job, uint64_t triggered,
				       bool *has_marks)
{
	uint8_t tag[sizeof(job->tag)];
	char marker[96];
	uint32_t audio_bytes = 0;
	bool marks = false;
	enum upload_reason error;

	if (marker_path(job->sid, marker) || upload_exact_read(marker, tag, sizeof(tag)) ||
	    memcmp(job->tag, tag, sizeof(tag))) {
		return FILE_CHANGED;
	}
	error = send_file(job, 0, &audio_bytes, &marks, false);
	if (error) {
		return error;
	}
	memset(&client.stats, 0, sizeof(client.stats));
	for (unsigned i = 1; i <= job->files; i++) {
		error = send_file(job, i, &audio_bytes, &marks, false);
		if (error) {
			return error;
		}
	}
	if (audio_bytes != job->bytes) {
		return FILE_CHANGED;
	}
	const struct cup_stats st = client.stats;

	error = send_file(job, CUP_MARKS, &audio_bytes, &marks, false);
	if (error) {
		return error;
	}
	k_mutex_lock(&upload_lock, K_FOREVER);
	*has_marks = marks;
	upload_state.phase = "committing";
	k_mutex_unlock(&upload_lock);
	int rc = cup_finish(&client, job->sid, job->files, marks);
	uint64_t end = cup_now_us();

	if (rc) {
		return protocol_error(rc);
	}
	k_mutex_lock(&upload_lock, K_FOREVER);
	upload_state.first_ms = st.first_data_us ? (st.first_data_us - triggered) / 1000 : 0;
	upload_state.stable_ms = st.first_data_us ? (st.committed_us - st.first_data_us) / 1000 : 0;
	upload_state.last_ms = st.last_data_us ? (end - st.last_data_us) / 1000 : 0;
	upload_state.elapsed_ms = (end - triggered) / 1000;
	upload_state.new_bytes = st.new_bytes;
	upload_state.read_ms = st.read_us / 1000;
	upload_state.hash_ms = st.hash_us / 1000;
	upload_state.send_ms = st.send_us / 1000;
	upload_state.rtt_us = st.rtt_us;
	upload_state.sent = st.sent;
	upload_state.retransmits = st.retransmits;
	upload_state.resumed = st.resumed;
	upload_state.wait_ms = st.wait_us / 1000;
	upload_state.backpressure = st.backpressure;
	upload_state.timeouts = st.timeouts;
	/* Includes the digest pass and any block rereads. Do not count these
	 * bytes toward goodput. NEWLIB_NANO avoids 64-bit printf on the wire. */
	upload_state.sd_kib_s = st.read_us ? st.read_bytes * 1000000 / st.read_us / 1024 : 0;
	k_mutex_unlock(&upload_lock);
	return REASON_NONE;
}

/* The FINISH receipt and the pending local cleanup state are already
 * durable. On restart recheck FINISH before touching the card. The DTLS
 * peer verifies each SHA-256 again via BEGIN; do not use recursive delete,
 * cached names alone, a live ACK or a legacy "synced" flag as evidence. */
static enum upload_reason release_session(unsigned index, const struct upload_job *job,
					  bool resumed)
{
	char marker[96];
	uint8_t tag[sizeof(job->tag)];
	bool marks = job->error == CLEANUP_MARKS;
	enum upload_reason error;

	if (!upload_needs_cleanup(job) || !ticket_matches(index, job) ||
	    marker_path(job->sid, marker)) {
		return FILE_CHANGED;
	}
	int rc = upload_exact_read(marker, tag, sizeof(tag));

	if (rc == -ENOENT) {
		/* Power failed after removing our final marker. No filesystem
		 * mutation is permitted without a positive tag match. */
		struct fs_dirent entry;

		if (!storage_build_session_metadata_path(job->sid, marker, sizeof(marker)) &&
		    fs_stat(marker, &entry) == -ENOENT) {
			return REASON_NONE;
		}
	}
	if (rc || memcmp(tag, job->tag, sizeof(tag))) {
		return FILE_CHANGED;
	}
	if (resumed) {
		rc = cup_finish(&client, job->sid, job->files, marks);
		if (rc) {
			return protocol_error(rc);
		}
	}
	/* Storage is held exclusively by the upload worker. A failed or
	 * cancelled check retains the remaining files and the retry ticket. */
	for (unsigned i = job->files; i; --i) {
		if (!upload_state.relaying) {
			wifi_activity_touch();
		}
		error = send_file(job, i, NULL, NULL, true);
		if (error) {
			return error;
		}
	}
	if (marks) {
		error = send_file(job, CUP_MARKS, NULL, NULL, true);
		if (error) {
			return error;
		}
	}
	error = send_file(job, 0, NULL, NULL, true);
	if (error) {
		return error;
	}
	if (upload_exact_read(marker, tag, sizeof(tag)) || memcmp(tag, job->tag, sizeof(tag))) {
		return FILE_CHANGED;
	}
	if (fs_unlink(marker)) {
		return STORAGE_FAILURE;
	}
	storage_prune_uploaded(job->sid, job->files);
	return REASON_NONE;
}

static enum upload_reason run_queue(enum upload_action action, unsigned target,
				    uint64_t triggered)
{
	unsigned from = action == MANUAL_ONE ? target : earliest;
	unsigned to = action == MANUAL_ONE ? target + 1 : upload_state.count;
	enum upload_reason result = REASON_NONE;

	storage_card_hold();
	if (storage_ensure_mounted()) {
		storage_card_release();
		return STORAGE_FAILURE;
	}
	for (unsigned i = from; i < to && !interrupted(); ++i) {
		struct upload_job job;

		if (upload_job_read(i, &job)) {
			result = STORAGE_FAILURE;
			break;
		}
		bool resumed = upload_needs_cleanup(&job);

		if (job.persisted && !resumed) {
			continue;
		}
		k_mutex_lock(&upload_lock, K_FOREVER);
		clear_file_metrics();
		upload_state.phase = "sending";
		memcpy(upload_state.session, job.sid, sizeof(job.sid));
		upload_state.current = i;
		upload_state.total = job.bytes;
		upload_state.done = upload_state.bps = 0;
		upload_state.persisted = false;
		k_mutex_unlock(&upload_lock);

		enum upload_reason error = REASON_NONE;
		bool marks = false;

		if (!resumed) {
			error = send_session(&job, triggered, &marks);
			job.persisted = error == REASON_NONE;
			job.error = error;
			if (job.persisted && ticket_matches(i, &job)) {
				job.error = marks ? CLEANUP_MARKS : CLEANUP_PENDING;
			}
			k_mutex_lock(&upload_lock, K_FOREVER);
			if (store_job(i, &job)) {
				/* Lost local commit: leave every SD file intact. */
				error = STORAGE_FAILURE;
			} else if (job.persisted) {
				upload_state.queued--;
				upload_state.cleaning += upload_needs_cleanup(&job);
			}
			k_mutex_unlock(&upload_lock);
		}
		if (!error) {
			k_mutex_lock(&upload_lock, K_FOREVER);
			upload_state.persisted = true;
			upload_state.done = job.bytes;
			if (upload_needs_cleanup(&job)) {
				upload_state.phase = "cleaning";
			}
			k_mutex_unlock(&upload_lock);

			if (upload_needs_cleanup(&job)) {
				error = release_session(i, &job, resumed);
				if (!error) {
					char ticket[64];

					job.error = REASON_NONE;
					k_mutex_lock(&upload_lock, K_FOREVER);
					if (store_job(i, &job)) {
						error = STORAGE_FAILURE;
					} else {
						upload_state.cleaning--;
						if (!ticket_path(i, ticket)) {
							(void)fs_unlink(ticket);
						}
					}
					k_mutex_unlock(&upload_lock);
				}
			}
		}
		if (!error && i == earliest) {
			++earliest;
		}
		if (error) {
			result = error;
			if (error != FILE_CHANGED && error != STORAGE_FAILURE) {
				break;
			}
		}
		triggered = cup_now_us();
	}
	storage_card_release();
	if (interrupted()) {
		return protocol_error(-ECANCELED);
	}
	return result;
}

static enum upload_reason run_live(void)
{
	int rc = cup_live_open(&client, live.sid);
	if (rc) {
		return rc == -EACCES ? LIVE_DENIED : protocol_error(rc);
	}
	k_mutex_lock(&upload_lock, K_FOREVER);
	upload_state.phase = "streaming";
	atomic_set(&link_open, 1);
	k_mutex_unlock(&upload_lock);
	unsigned misses = 0;
	enum upload_reason result = REASON_NONE;

	while (!interrupted()) {
		struct live_burst *burst = live_capture_take(&capture);

		if (!burst) {
			if (!atomic_get(&want_live)) {
				break;
			}
			/* No per-frame polling on the radio thread. A bounded wait
			 * catches a lost link even when the microphone stalls. */
			k_sem_take(&live_ready, K_MSEC(2100));
			continue;
		}
		uint32_t begin = k_uptime_get_32();

		if (begin - burst->ready_ms > 1000) {
			live_burst_release(burst);
			continue;
		}
		uint16_t confirmed = 0;
		uint32_t sent = client.stats.sent, repaired = client.stats.retransmits;
		rc = cup_live_send(&client, live.sid, burst->first, burst->bytes,
				   burst->count, &confirmed);
		uint32_t now = k_uptime_get_32();
		live_burst_release(burst);

		k_mutex_lock(&upload_lock, K_FOREVER);
		if (confirmed) {
			if (!live.confirmed) {
				live.first_ms = now - live.started_ms;
			}
			live.last_ms = now;
			live.ack_ms = now - begin;
			live.confirmed += confirmed;
			live.reason = REASON_NONE;
			live_backoff = 10;
		}
		live.packets += client.stats.sent - sent;
		live.repairs += client.stats.retransmits - repaired;
		upload_state.rtt_us = client.stats.rtt_us;
		upload_state.timeouts = client.stats.timeouts;
		k_mutex_unlock(&upload_lock);
		if (!rc) {
			misses = 0;
		} else if ((rc != -ETIMEDOUT && rc != -ENODATA) || ++misses >= 3) {
			result = rc == -EACCES ? LIVE_DENIED : protocol_error(rc);
			break;
		}
	}
	atomic_clear(&link_open);
	if (!interrupted()) {
		(void)cup_live_close(&client, live.sid);
	} else if (!result) {
		result = protocol_error(-ECANCELED);
	}
	return result;
}

static enum upload_reason transfer_on_path(struct upload_config *cfg, enum upload_action action,
					   unsigned target, uint64_t triggered)
{
	enum upload_reason result = authenticate(cfg);

	if (result) {
		return result;
	}
	if (action == LIVE_AUDIO) {
		result = run_live();
		/* An authenticated refusal precedes all live audio. A device whose
		 * previous firmware did not distinguish default from explicit off
		 * learns the server's persisted choice without sending a frame. */
		if (result == LIVE_DENIED && !cfg->flags) {
			k_mutex_lock(&upload_lock, K_FOREVER);
			if (!upload_config_read(cfg) && !cfg->flags) {
				cfg->flags = UPLOAD_LIVE_OFF;
				(void)upload_config_write(cfg);
			}
			k_mutex_unlock(&upload_lock);
		}
	} else if (action != CHECK_SERVER && action != CHECK_LINK &&
		   (upload_state.queued || upload_state.cleaning)) {
		result = run_queue(action, target, triggered);
	}
	upload_dtls_close(&channel);
	return result;
}

static enum upload_reason run_once(enum upload_action action, unsigned target)
{
	struct upload_config cfg;
	enum upload_reason result = NO_PROFILE, deferred = REASON_NONE;
	uint64_t triggered = cup_now_us();
	bool realtime = action == LIVE_AUDIO;
	bool automatic = action == AUTO_PENDING || realtime;
	unsigned first = (action == JOIN_ONLY || automatic) ? target : 0;
	unsigned old_timeout = 0;
	tried_relay = false;

	k_mutex_lock(&upload_lock, K_FOREVER);
	if (profiles_edited && action == JOIN_ONLY) {
		k_mutex_unlock(&upload_lock);
		return PAUSED;
	}
	if (upload_config_read(&cfg)) {
		k_mutex_unlock(&upload_lock);
		return STORAGE_FAILURE;
	}
	if (profiles_edited && automatic) {
		first = next_profile;
		profiles_edited = false;
	}
	k_mutex_unlock(&upload_lock);
	if (automatic && first >= cfg.count) {
		first = 0;
	}
	if (action == AUTO_PENDING && scan_due) {
		/* Avoid powering Wi-Fi for an empty card on every cold boot. */
		result = check_card(&deferred);
		if (result || (!activate_due && !upload_state.queued && !upload_state.cleaning)) {
			mbedtls_platform_zeroize(&cfg, sizeof(cfg));
			if (!battery_wifi_allowed()) {
				return LOW_BATTERY;
			}
			return result ? result : deferred;
		}
		k_mutex_lock(&upload_lock, K_FOREVER);
		upload_state.verified = upload_state.authorized = false;
		k_mutex_unlock(&upload_lock);
		triggered = cup_now_us();
	}
	if (realtime) {
		if (!upload_live_configured(&cfg) || upload_expired(&cfg)) {
			mbedtls_platform_zeroize(&cfg, sizeof(cfg));
			return AUTH_EXPIRED;
		}
		old_timeout = wifi_sta_ps_config((unsigned)-1);
		wifi_sta_ps_config(80);
	}
	k_mutex_lock(&upload_lock, K_FOREVER);
	const bool cooling = automatic && !wifi_is_sta_connected() && k_uptime_get() < wifi_retry_at;
	k_mutex_unlock(&upload_lock);
	for (unsigned n = first; action != CHECK_LINK && !cooling && n < cfg.count && !transfer_cancelled(); n++) {
		/* Reuse an established link. Only an explicit Wi-Fi test should
		 * force an association with a specific profile. */
		result = automatic && wifi_is_sta_connected() ? REASON_NONE :
			 join_network(&cfg.profiles[n], n, realtime);
		if (!result) {
			uint32_t join_ms = (cup_now_us() - triggered) / 1000;
			struct wifi_link_sample sample = wifi_current_link();

			k_mutex_lock(&upload_lock, K_FOREVER);
			if (transfer_cancelled()) {
				k_mutex_unlock(&upload_lock);
				disconnect_wifi(realtime);
				result = PAUSED;
				break;
			}
			if (!profiles_edited) {
				wifi_retry_reset(action == JOIN_ONLY ? n : 0);
				upload_state.joined = true;
			}
			upload_state.join_ms = join_ms;
			upload_state.band_mhz = sample.band_mhz;
			upload_state.channel = sample.channel;
			upload_state.rssi = sample.rssi;
			k_mutex_unlock(&upload_lock);
			if (action != JOIN_ONLY) {
				result = transfer_on_path(&cfg, action, target, triggered);
			}
		}
		/* One profile per background wake. Foreground server tests and
		 * explicit retry-all still perform immediate ordered failover. */
		bool failover = wifi_failure(result) || result == SERVER_UNREACHABLE;
		k_mutex_lock(&upload_lock, K_FOREVER);
		bool edited = profiles_edited;
		if (!edited) {
			upload_state.failures[n] = result;
			if (automatic && failover) {
				next_profile = (n + 1) % cfg.count;
			}
		}
		k_mutex_unlock(&upload_lock);
		disconnect_wifi(realtime);
		if (edited || automatic || action == JOIN_ONLY || !failover) {
			break;
		}
	}
	/* Never turn a Wi-Fi test into a phone test, or fall back after a
	 * credential failure. A linking relay is isolated from audio traffic. */
	if (action != JOIN_ONLY && !transfer_cancelled() && battery_wifi_allowed() &&
	    (action == CHECK_LINK || cooling || !cfg.count || wifi_failure(result)) &&
	    (action == CHECK_LINK || upload_relay_refresh(cfg.grant, transfer_cancelled)) &&
	    upload_relay_open(cfg.grant, action == CHECK_LINK)) {
		tried_relay = true;
		k_mutex_lock(&upload_lock, K_FOREVER);
		if (!profiles_edited && !cooling && wifi_failure(result)) {
			wifi_backoff();
		}
		upload_state.relaying = true;
		upload_state.joined = false;
		upload_state.verified = upload_state.authorized = false;
		k_mutex_unlock(&upload_lock);
		result = transfer_on_path(&cfg, action, target, triggered);
		upload_relay_close();
		k_mutex_lock(&upload_lock, K_FOREVER);
		upload_state.relaying = false;
		k_mutex_unlock(&upload_lock);
	} else if (cooling) {
		result = LINK_LOST;
	}
	if (realtime) {
		wifi_sta_ps_config(old_timeout);
	}
	mbedtls_platform_zeroize(&client, sizeof(client));
	mbedtls_platform_zeroize(&cfg, sizeof(cfg));
	if (!result) {
		result = deferred;
	}
	return !battery_wifi_allowed() ? LOW_BATTERY : (transfer_cancelled() ? PAUSED : result);
}

static void worker(void *a, void *b, void *c)
{
	for (;;) {
		k_sem_take(&start_work, K_FOREVER);
		enum upload_reason reason = run_once(requested, requested_index);
		size_t free = 0, high = 0;

#ifdef CONFIG_MBEDTLS_MEMORY_DEBUG
		size_t blocks = 0;

		mbedtls_memory_buffer_alloc_max_get(&high, &blocks);
#endif
		(void)k_thread_stack_space_get(k_current_get(), &free);
		k_mutex_lock(&upload_lock, K_FOREVER);
		upload_state.crypto_high = high;
		upload_state.stack_free = free;
		upload_state.reason = reason;
		upload_state.phase = reason == REASON_NONE ? "complete" :
			(reason == PAUSED || reason == LOW_BATTERY ? "paused" : "failed");
		if (reason == AUTH_DENIED || reason == AUTH_EXPIRED) {
			upload_state.authorized = false;
		}
		atomic_clear(&active);
		unsigned wifi_wait_s = 0;
		if (wifi_failure(reason) || (tried_relay && reason == SERVER_UNREACHABLE) ||
		    (profiles_edited && reason == NO_PROFILE)) {
			int64_t remaining = wifi_retry_at - k_uptime_get();
			if (profiles_edited) {
				wifi_wait_s = 2;
			} else if (remaining > 0) {
				wifi_wait_s = (remaining + 999) / 1000;
			} else if (!tried_relay) {
				wifi_wait_s = wifi_backoff();
			} else {
				wifi_wait_s = 2;
			}
		}
		if (requested == LIVE_AUDIO) {
			live.reason = reason;
			if (!atomic_get(&want_live)) {
				live_burst_release(live_capture_take(&capture));
				if (pending_work() && !record_next) {
					transfer_kick();
				}
			} else if (!record_next) {
				if (!reason || reason == PAUSED) {
					/* Resume may have arrived while Wi-Fi was stopping. */
					request_live();
				} else if (wifi_wait_s) {
					k_work_reschedule(&retry_work, K_SECONDS(wifi_wait_s));
				} else if (reason != AUTH_EXPIRED && reason != AUTH_DENIED &&
					   reason != LIVE_DENIED && reason != SERVER_IDENTITY &&
					   reason != LOW_BATTERY && reason != NO_MEMORY) {
					k_work_reschedule(&retry_work, K_SECONDS(live_backoff));
					live_backoff = MIN(120U, live_backoff * 2);
				}
			}
		}
		if (record_next) {
			record_next = false;
			if (clip_post_event(CLIP_EVENT_START)) {
				display_post_error("Cannot Record", "Try Again");
			}
		} else if (reason && pending_work() && requested != LIVE_AUDIO &&
			   reason != AUTH_EXPIRED && reason != AUTH_DENIED &&
			   reason != SERVER_IDENTITY && reason != FILE_CHANGED && reason != PAUSED) {
			if (wifi_wait_s) {
				k_work_reschedule(&retry_work, K_SECONDS(wifi_wait_s));
			} else {
				k_work_reschedule(&retry_work, K_SECONDS(retry_seconds));
				retry_seconds = MIN(900U, retry_seconds * 2);
			}
		} else if (!reason && requested != LIVE_AUDIO) {
			retry_seconds = 10;
			if (pending_work() && requested != AUTO_PENDING) {
				k_work_reschedule(&retry_work, K_SECONDS(2));
			}
		}
		k_mutex_unlock(&upload_lock);
	}
}

K_THREAD_DEFINE(upload_task, CONFIG_CLIP_TRANSFER_STACK_SIZE, worker, NULL, NULL, NULL,
		CONFIG_CLIP_TRANSFER_THREAD_PRIORITY, 0, 0);

int transfer_init(void)
{
	struct upload_config cfg;
	char path[48];
	int rc;

	sys_put_be32(nrf_ficr_deviceid_get(NRF_FICR, 1), device_id);
	sys_put_be32(nrf_ficr_deviceid_get(NRF_FICR, 0), device_id + 4);
	rc = upload_control_register();
	if (!rc) {
		rc = upload_config_init(device_id);
	}
	if (!rc) {
		rc = upload_config_read(&cfg);
	}
	if (!rc) {
		/* On the first boot after upgrading, an already provisioned
		 * recorder must not require a now-removed phone setting. */
		if (cfg.grant[0] && !cfg.automatic) {
			cfg.automatic = true;
			rc = upload_config_write(&cfg);
		}
	}
	if (!rc) {
		rc = make_dir(&cfg, path);
	}
	if (!rc) {
		rc = select_queue(path);
	}
	mbedtls_platform_zeroize(&cfg, sizeof(cfg));
	if (rc) {
		upload_state.reason = STORAGE_FAILURE;
	}
	return rc;
}
