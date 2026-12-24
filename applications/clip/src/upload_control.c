/* SPDX-License-Identifier: Apache-2.0 */
#include "at_server.h"
#include "ble.h"
#include "clip_event.h"
#include "display.h"
#include "transfer.h"
#include "transport.h"
#include "upload_relay.h"
#include "upload_service.h"
#include "upload_route.h"
#include "wifi.h"
#include <errno.h>
#include <mbedtls/platform_util.h>
#include <psa/crypto.h>
#include <stdio.h>
#include <stdlib.h>
#include <string.h>
#include <zephyr/random/random.h>
#include <zephyr/sys/byteorder.h>

#define BOOL(x) ((x) ? "true" : "false")

static struct upload_stage stage;
static uint32_t epoch;
static char pin[7];
static char route_nonce[33];
static int64_t route_until;
static int tries;
static int64_t allow_until, pin_until, cooldown;
static struct k_work_delayable clean_work;

int64_t upload_wifi_edit_until(void)
{
	return stage.kind == 'H' && stage.link && stage.link == ble_control_epoch() ?
		stage.until : 0;
}

static void invalidate(void)
{
	allow_until = pin_until = route_until = 0;
	mbedtls_platform_zeroize(pin, sizeof(pin));
	upload_stage_clear(&stage);
}

static void clean_secrets(struct k_work *work)
{
	k_mutex_lock(&upload_lock, K_FOREVER);
	int64_t now = k_uptime_get();

	if (ble_control_epoch() != epoch) {
		invalidate();
	} else {
		if (stage.link && now >= stage.until) {
			upload_stage_clear(&stage);
		}
		if (pin[0] && now >= pin_until) {
			mbedtls_platform_zeroize(pin, sizeof(pin));
		}
		if (stage.link || pin[0]) {
			k_work_reschedule(&clean_work, K_SECONDS(1));
		}
	}
	k_mutex_unlock(&upload_lock);
}

static int own(const struct at_cmd_ctx *ctx, int64_t now)
{
	if (now < cooldown) {
		return -EAGAIN;
	}
	if (ctx->type == AT_CMD_TYPE_EXEC) {
		uint32_t value;

		invalidate();
		if (sys_csrand_get(&value, sizeof(value))) {
			return -EIO;
		}
		snprintf(pin, sizeof(pin), "%06u", value % 1000000U);
		display_post_notice("Confirm code", pin);
		pin_until = now + 60000;
		k_work_reschedule(&clean_work, K_SECONDS(1));
		return 0;
	}
	if (now >= pin_until || !pin[0] || !ctx->args || strlen(ctx->args) != 6) {
		return -ETIMEDOUT;
	}
	uint8_t diff = 0;

	for (unsigned n = 0; n < 6; ++n) {
		diff |= ctx->args[n] ^ pin[n];
	}
	if (diff) {
		if (++tries >= 3) {
			invalidate();
			cooldown = now + 60000;
			tries = 0;
		}
		return -EPERM;
	}
	invalidate();
	tries = 0;
	allow_until = now + 300000;
	display_post_notice("Clip", "Confirmed");
	return 0;
}

bool upload_owner_present(uint32_t link)
{
	k_mutex_lock(&upload_lock, K_FOREVER);
	bool ok = link && link == epoch && link == ble_control_epoch() &&
		  k_uptime_get() < allow_until;

	k_mutex_unlock(&upload_lock);
	return ok;
}

static const char *error_name(int rc)
{
	switch (rc) {
	case -EAGAIN: return "try_later";
	case -EBUSY: return "busy";
	case -EPERM: return "control_denied";
	case -EACCES: return "authorization_required";
	case -ETIME: return "authorization_expired";
	case -ENETDOWN: return "no_profile";
	case -ETIMEDOUT: return "control_timeout";
	case -ENOSPC: return "storage_full";
	case -ENOENT: return "no_pending_job";
	case -EIO: return "storage_error";
	default: return "invalid_parameter";
	}
}

static int status_reply(const struct upload_config *cfg, char *out, size_t len, bool owned)
{
	char device[17], host[16], scope[33] = {0};
	const struct upload_state *s = &upload_state;
	bool granted = cfg->grant[0];
	const char *name = granted ? upload_route_name(cfg) : NULL;
	bool expired = upload_expired(cfg);

	transfer_device_id(device, sizeof(device));
	if (cfg->grant[GRANT_ROUTE] == GRANT_ROUTE_DNS) {
		memcpy(host, "id:", 3);
		bin2hex(cfg->grant + GRANT_SERVER, 4, host + 3, sizeof(host) - 3);
	} else {
		upload_ipv4(cfg, host);
	}
	if (granted) {
		bin2hex(cfg->grant + GRANT_SCOPE, 16, scope, sizeof(scope));
	}
	return snprintf(out, len,
		"{\"ok\":true,\"data\":{\"device\":\"%s\",\"server\":\"%s\",\"port\":%u,"
		"\"scope_id\":\"%s\",\"expires\":%u,\"owned\":%s,\"provisioned\":%s,\"dns\":%s,"
		"\"host\":\"%s\",\"wifi\":%s,\"joined\":%s,\"profile\":%d,\"verified\":%s,\"authorized\":%s,"
		"\"active\":%s,\"wifi_probe\":%s,\"wifi_edit\":%s,\"wifi_idle\":%s,"
		"\"relaying\":%s,\"relay_ready\":%s,\"relay_verified\":%s,"
		"\"phase\":\"%s\",\"reason\":\"%s\",\"auto\":%s,"
		"\"queued\":%u,\"count\":%u,\"session\":\"%s\",\"done\":%u,\"total\":%u,"
		"\"bps\":%u,\"persisted\":%s,\"protection\":\"%s\",\"live\":true,"
		"\"archive_cleanup\":true,\"backfill\":true,\"cleaning\":%u,\"catalog\":1,"
		"\"failures\":[\"%s\",\"%s\",\"%s\",\"%s\",\"%s\"]}}",
		device, granted ? host : "", sys_get_be16(cfg->grant + GRANT_PORT),
		scope, sys_get_be32(cfg->grant + GRANT_EXPIRES), BOOL(owned), BOOL(granted),
		BOOL(name), name ? name : "",
		BOOL(wifi_is_sta_connected()), BOOL(s->joined), s->profile, BOOL(s->verified),
		BOOL(s->authorized && !expired), BOOL(transfer_is_active()), BOOL(upload_wifi_probe()),
		BOOL(upload_can_edit_wifi()), BOOL(!upload_is_busy() || upload_wifi_probe()),
		BOOL(s->relaying), BOOL(upload_relay_matches(cfg->grant, false)),
		BOOL(s->relay_epoch && s->relay_epoch == ble_control_epoch() &&
		     s->verified && s->authorized && !expired), s->phase,
		upload_reason_string(expired ? AUTH_EXPIRED : s->reason), BOOL(cfg->automatic),
		s->queued, s->count, s->session, s->done, s->total, s->bps, BOOL(s->persisted),
		upload_hardware_protected() ? "kmu" : "software",
		s->cleaning, upload_reason_string(s->failures[0]), upload_reason_string(s->failures[1]),
		upload_reason_string(s->failures[2]), upload_reason_string(s->failures[3]),
		upload_reason_string(s->failures[4]));
}

static int metrics_reply(char *out, size_t len)
{
	const struct upload_state *s = &upload_state;

	return snprintf(out, len,
		"{\"ok\":true,\"data\":{\"join_ms\":%u,\"handshake_ms\":%u,"
		"\"first_ms\":%u,\"last_ms\":%u,\"stable_ms\":%u,\"elapsed_ms\":%u,"
		"\"read_ms\":%u,\"hash_ms\":%u,\"send_ms\":%u,\"new_bytes\":%u,"
		"\"rtt_us\":%u,\"sent\":%u,\"retransmits\":%u,"
		"\"band_mhz\":%u,\"channel\":%u,\"rssi_dbm\":%d,\"sd_kib_s\":%u,"
		"\"wait_ms\":%u,\"resumed\":%u,\"backpressure\":%u,\"timeouts\":%u,"
		"\"crypto_peak\":%u,\"stack_free\":%u,\"payload\":%d,\"window\":%d}}",
		s->join_ms, s->handshake_ms, s->first_ms, s->last_ms, s->stable_ms,
		s->elapsed_ms, s->read_ms, s->hash_ms, s->send_ms, s->new_bytes, s->rtt_us,
		s->sent, s->retransmits, s->band_mhz, s->channel, s->rssi, s->sd_kib_s,
		s->wait_ms, s->resumed, s->backpressure, s->timeouts,
		(unsigned)s->crypto_high, (unsigned)s->stack_free,
		CONFIG_CLIP_UPLOAD_PAYLOAD, CONFIG_CLIP_UPLOAD_WINDOW);
}

static int profiles_reply(const struct upload_config *cfg, char *out, size_t len)
{
	unsigned open_mask = 0;

	for (int i = 0; i < cfg->count; ++i) {
		if (cfg->profiles[i].open) {
			open_mask |= 1U << i;
		}
	}
	int n = snprintf(out, len, "{\"ok\":true,\"data\":{\"open_mask\":%u,\"profiles\":[", open_mask);

	for (int i = 0; i < cfg->count && n > 0 && (size_t)n < len; i++) {
		char ssid[65];

		bin2hex((const uint8_t *)cfg->profiles[i].ssid, strlen(cfg->profiles[i].ssid),
			ssid, sizeof(ssid));
		n += snprintf(out + n, len - n, "%s\"%s\"", i ? "," : "", ssid);
	}
	if (n < 0 || (size_t)n >= len) {
		return -EIO;
	}
	return n + snprintf(out + n, len - n, "]}}");
}

static int job_reply(unsigned index, char *out, size_t len)
{
	struct upload_job job;

	if (upload_job_read(index, &job)) {
		return -ENOENT;
	}
	return snprintf(out, len, "{\"ok\":true,\"data\":{\"index\":%u,\"session\":\"%s\","
			"\"total\":%u,\"files\":%u,\"auto\":%s,\"persisted\":%s,"
			"\"cleanup_pending\":%s,\"reason\":\"%s\"}}",
			index, job.sid, job.bytes, job.files, BOOL(job.automatic),
			BOOL(job.persisted), BOOL(upload_needs_cleanup(&job)),
				upload_reason_string(job.error));
}

static bool verify_mac(const uint8_t *grant, const uint8_t *message, size_t size,
		       const uint8_t *tag)
{
	psa_key_attributes_t attr = PSA_KEY_ATTRIBUTES_INIT;
	mbedtls_svc_key_id_t id = MBEDTLS_SVC_KEY_ID_INIT;
	const psa_algorithm_t alg = PSA_ALG_HMAC(PSA_ALG_SHA_256);

	psa_set_key_type(&attr, PSA_KEY_TYPE_HMAC);
	psa_set_key_usage_flags(&attr, PSA_KEY_USAGE_VERIFY_MESSAGE);
	psa_set_key_algorithm(&attr, alg);
	psa_status_t rc = psa_import_key(&attr, grant + GRANT_KEY, 32, &id);

	psa_reset_key_attributes(&attr);
	if (rc != PSA_SUCCESS) {
		return false;
	}
	rc = psa_mac_verify(id, alg, message, size, tag, RENEWAL_TAG_SIZE);
	return psa_destroy_key(id) == PSA_SUCCESS && rc == PSA_SUCCESS;
}

/* Only the same authenticated phone can request this proof. It covers the
 * exact replacement grant. An old proof fails after rotation. */
static bool verified_renewal(const uint8_t *old, const uint8_t *next)
{
	static const char domain[] = "clip-renew/1 ";
	uint8_t message[sizeof(domain) - 1 + GRANT_SIZE];

	if (old[0] != 1 || memcmp(old + GRANT_SERVER, next + GRANT_SERVER, 6) ||
	    memcmp(old + GRANT_DEVICE, next + GRANT_DEVICE, 24) ||
	    !memcmp(old + GRANT_HANDLE, next + GRANT_HANDLE, 16) ||
	    !memcmp(old + GRANT_KEY, next + GRANT_KEY, 32)) {
		return false;
	}
	memcpy(message, domain, sizeof(domain) - 1);
	memcpy(message + sizeof(domain) - 1, next, GRANT_SIZE);
	bool ok = verify_mac(old, message, sizeof(message), next + GRANT_SIZE);

	mbedtls_platform_zeroize(message, sizeof(message));
	return ok;
}

/* A route change is bound to this BLE epoch and this installed key. The
 * nonce is single-use even if a proof is rejected or storage fails. */
static bool verified_route(const struct upload_config *cfg, int64_t now)
{
	static const char domain[] = "clip-route/1 ";
	uint8_t message[sizeof(domain) - 1 + sizeof(route_nonce) + UPLOAD_HOST_MAX];
	size_t prefix = sizeof(domain) - 1;
	size_t len = stage.expected - RENEWAL_TAG_SIZE;
	int64_t until = route_until;

	route_until = 0;
	if (now >= until || !cfg->grant[0] || upload_expired(cfg)) {
		return false;
	}
	memcpy(message, domain, prefix);
	memcpy(message + prefix, route_nonce, sizeof(route_nonce) - 1);
	prefix += sizeof(route_nonce);
	message[prefix - 1] = ' ';
	memcpy(message + prefix, stage.data, len);
	return verify_mac(cfg->grant, message, prefix + len, stage.data + len);
}

static int save_profiles(struct upload_config *cfg, unsigned first)
{
	/* The worker has its own snapshot. Only change the encrypted settings
	 * for the next connection, never the grant or the running radio. */
	int rc = upload_config_write(cfg);

	if (!rc) {
		/* The last successful join referred to a particular slot and
		 * password. Editing the list invalidates that result. */
		upload_state.joined = false;
		upload_state.profile = -1;
		memset(upload_state.failures, 0, sizeof(upload_state.failures));
		upload_profiles_changed(first);
	}
	return rc;
}

static int set_config(struct upload_config *cfg, const char *args, int64_t now, bool owned)
{
	/* H is a Wi-Fi profile. R and N require server proofs at commit. T changes
	 * trust and must have a fresh display approval for the entire write. */
	if (!owned && (!strncmp(args, "B,T,", 4) ||
		       (strncmp(args, "B,", 2) && stage.kind == 'T'))) {
		upload_stage_clear(&stage);
		return -EPERM;
	}
	int rc = upload_stage_feed(&stage, epoch, now, args);

	if (rc <= 0) {
		if (!rc) {
			k_work_reschedule(&clean_work, K_SECONDS(1));
		}
		return rc;
	}
	bool renewal = stage.kind == 'R';
	bool route = stage.kind == 'N';
	bool replace = stage.kind == 'T' || renewal;
	unsigned first = 0;

	if ((stage.kind == 'T' && !owned) ||
	    (route && !verified_route(cfg, now)) ||
	    (renewal && !verified_renewal(cfg->grant, stage.data))) {
		upload_stage_clear(&stage);
		return -EPERM;
	}

	if (route) {
		memset(cfg->hostname, 0, sizeof(cfg->hostname));
		memcpy(cfg->hostname, stage.data, stage.expected - RENEWAL_TAG_SIZE);
		cfg->grant[GRANT_ROUTE] = GRANT_ROUTE_DNS;
		rc = 0;
	} else if (replace) {
		bool same = !memcmp(cfg->grant + GRANT_SCOPE, stage.data + GRANT_SCOPE, 16);

		if (same && memcmp(cfg->grant + GRANT_SERVER, stage.data + GRANT_SERVER, 6)) {
			upload_stage_clear(&stage);
			return -EINVAL;
		}
		/* New destinations use the live default. Renewing or repairing the
		 * same recording scope must preserve the switch in either direction. */
		cfg->automatic = true;
		if (!same) {
			cfg->flags = 0;
		}
		if (renewal) {
			/* A signed key renewal has no authority to change the route. */
			stage.data[GRANT_ROUTE] = cfg->grant[GRANT_ROUTE];
		} else {
			memset(cfg->hostname, 0, sizeof(cfg->hostname));
			memcpy(cfg->hostname, stage.data + GRANT_SIZE, stage.expected - GRANT_SIZE);
		}
		memcpy(cfg->grant, stage.data, GRANT_SIZE);
		rc = 0;
	} else {
		/* Prefer this network once without changing saved priority. */
		rc = upload_profile_set(cfg, stage.data, stage.expected, &first);
		if (rc == -ENOSPC) {
			rc = -E2BIG;
		}
	}
	upload_stage_clear(&stage);
	if (!rc && ble_control_epoch() == epoch) {
		if (route) {
			rc = upload_change_route(cfg);
		} else {
			rc = replace ? upload_change_config(cfg, true) : save_profiles(cfg, first);
		}
		if (!rc && (replace || route)) {
			/* Never leave unrelated management operations unlocked. */
			invalidate();
			if (cfg->automatic) {
				transfer_kick();
			}
		}
		return rc;
	}
	return rc ? rc : -EPERM;
}

static bool parse_index(const char *args, unsigned *index)
{
	if (!args || args[1] != ',' || args[2] < '0' || args[2] > '9') {
		return false;
	}
	char *end;
	unsigned long value = strtoul(args + 2, &end, 10);

	if (*end || value > UINT16_MAX) {
		return false;
	}
	*index = value;
	return true;
}

static int handle(const struct at_cmd_ctx *ctx, struct upload_config *cfg, char *out, size_t len)
{
	const char *arg = ctx->args ? ctx->args : "";
	bool query = ctx->type == AT_CMD_TYPE_READ || ctx->type == AT_CMD_TYPE_TEST;
	int64_t now = k_uptime_get();
	unsigned i;
	int rc;

	if (ctx->transport_type != TRANSPORT_TYPE_BLE || !ctx->link_epoch ||
	    ctx->link_epoch != ble_control_epoch()) {
		return -EPERM;
	}
	if (ctx->link_epoch != epoch) {
		invalidate();
		epoch = ctx->link_epoch;
	}
	if (ctx->type == AT_CMD_TYPE_SET &&
	    ((!strcmp(ctx->name, "CFG") && !strncmp(arg, "B,H,", 4)) ||
	     !strcmp(ctx->name, "NET"))) {
		upload_yield_wifi();
		/* The link may have changed while the worker released the radio. */
		if (ctx->link_epoch != ble_control_epoch() || ctx->link_epoch != epoch) {
			return -EPERM;
		}
		now = k_uptime_get();
	}
	if (!strcmp(ctx->name, "FWUP")) {
		/* Firmware approval must also work with a damaged upload config. */
		if (upload_is_busy()) {
			return -EBUSY;
		}
		return clip_event_ota_authorize(ctx->link_epoch,
				ctx->type == AT_CMD_TYPE_EXEC ? NULL : arg);
	}
	if (upload_config_read(cfg)) {
		return -EIO;
	}
	bool owned = now < allow_until;
	bool up = !strcmp(ctx->name, "UP");

	if (up && query) {
		return status_reply(cfg, out, len, owned);
	}
	if (up && *arg == 'Q' && parse_index(arg, &i)) {
		return job_reply(i, out, len);
	}
	if (up && !strcmp(arg, "M")) {
		return metrics_reply(out, len);
	}
	if (up && !strcmp(arg, "V")) {
		struct upload_live st;

		upload_live_snapshot(&st);
		return snprintf(out, len,
			"{\"ok\":true,\"data\":{\"v\":1,\"enabled\":%s,\"recording\":%s,"
			"\"streaming\":%s,\"session\":\"%s\",\"captured_frames\":%u,"
			"\"confirmed_frames\":%u,\"packets\":%u,\"repairs\":%u,"
			"\"first_ms\":%u,\"ack_ms\":%u,\"reason\":\"%s\"}}",
			BOOL(upload_live_configured(cfg)), BOOL(st.recording), BOOL(st.streaming),
			st.sid, st.captured, st.confirmed, st.packets, st.repairs,
			st.first_ms, st.ack_ms, upload_reason_string(st.reason));
	}
	if (!strcmp(ctx->name, "NET") && query) {
		return profiles_reply(cfg, out, len);
	}
	/* A fragmented grant must never inherit the profile exception. */
	bool profile = ctx->type == AT_CMD_TYPE_SET &&
		((!strcmp(ctx->name, "CFG") &&
		  (!strncmp(arg, "B,H,", 4) ||
		   (stage.kind == 'H' && (!strncmp(arg, "D,", 2) || !strcmp(arg, "C"))))) ||
		 (!strcmp(ctx->name, "NET") && (!strncmp(arg, "M,", 2) || !strncmp(arg, "D,", 2))));
	if (profile ? !upload_can_edit_wifi() : upload_is_busy()) {
		if (up && owned && !strcmp(arg, "X") && transfer_is_active()) {
			transfer_cancel();
		}
		return -EBUSY;
	}
	if (!strcmp(ctx->name, "OWN")) {
		return own(ctx, now);
	}
	if (!strcmp(ctx->name, "CFG")) {
		return set_config(cfg, arg, now, owned);
	}
	if (up && ctx->type == AT_CMD_TYPE_SET && !strcmp(arg, "N")) {
		uint8_t nonce[16];

		route_until = 0;
		if (!cfg->grant[0] || upload_expired(cfg)) {
			return -EACCES;
		}
		if (sys_csrand_get(nonce, sizeof(nonce))) {
			return -EIO;
		}
		bin2hex(nonce, sizeof(nonce), route_nonce, sizeof(route_nonce));
		route_until = now + 60000;
		return snprintf(out, len, "{\"ok\":true,\"data\":{\"nonce\":\"%s\"}}", route_nonce);
	}
	if (!strcmp(ctx->name, "NET")) {
		if (*arg == 'C' && parse_index(arg, &i)) {
			return upload_request(JOIN_ONLY, i);
		}
		if (*arg == 'D' && parse_index(arg, &i)) {
			rc = upload_profile_delete(cfg, i);
		} else if (strlen(arg) == 5 && !strncmp(arg, "M,", 2) && arg[3] == ',') {
			rc = upload_profile_move(cfg, arg[2] - '0', arg[4] - '0');
		} else {
			return -EINVAL;
		}
		return rc ? rc : save_profiles(cfg, 0);
	}
	if (up && !strcmp(arg, "T")) {
		if (upload_relay_matches(cfg->grant, true)) {
			/* A phone awaiting approval may carry only the authenticated
			 * HELLO for a fresh, display-confirmed linking operation. */
			if (!owned || allow_until - now < 240000) {
				return -EPERM;
			}
			rc = upload_request(CHECK_LINK, 0);
			if (!rc) {
				invalidate();
			}
			return rc;
		}
		return upload_request(CHECK_SERVER, 0);
	}
	if (!owned) {
		upload_stage_clear(&stage);
		return -EPERM;
	}
	if (up && !strcmp(arg, "X")) {
		cfg->automatic = false;
		cfg->flags = 0;
		memset(cfg->grant, 0, sizeof(cfg->grant));
		memset(cfg->hostname, 0, sizeof(cfg->hostname));
		rc = upload_change_config(cfg, true);
		invalidate();
		return rc;
	}
	if (up && (!strcmp(arg, "L,1") || !strcmp(arg, "L,0"))) {
		if (arg[2] == '1') {
			/* This is a persistent preference. Each recording separately
			 * checks for a Wi-Fi profile or a matching live relay lease. */
			if (allow_until - now < 240000 || !cfg->automatic || !cfg->grant[0] ||
			    upload_expired(cfg)) {
				return -EACCES;
			}
			cfg->flags = UPLOAD_LIVE;
		} else if (cfg->automatic && cfg->grant[0]) {
			cfg->flags = UPLOAD_LIVE_OFF;
		}
		rc = upload_change_config(cfg, false);
		invalidate();
		return rc;
	}
	if (up && !strcmp(arg, "S")) {
		return upload_request(MANUAL_ALL, 0);
	}
	if (up && *arg == 'R' && parse_index(arg, &i)) {
		return upload_request(MANUAL_ONE, i);
	}
	return -EINVAL;
}

static int catalog_handler(const struct at_cmd_ctx *ctx, char *out, size_t len)
{
	const char *before = "";

	/* Read-only summaries stay on the current encrypted, paired link. */
	if (ctx->transport_type != TRANSPORT_TYPE_BLE || !ctx->link_epoch ||
	    ctx->link_epoch != ble_control_epoch()) {
		return -EPERM;
	}
	if (ctx->type == AT_CMD_TYPE_SET) {
		before = ctx->args;
		if (!before || strlen(before) != 14 || strspn(before, "0123456789") != 14) {
			return -EINVAL;
		}
	} else if (ctx->type != AT_CMD_TYPE_READ) {
		return -EINVAL;
	}
	int rc = transfer_catalog(before, out, len);

	return ctx->link_epoch == ble_control_epoch() ? rc : -EPERM;
}

static int control_handler(struct at_cmd_ctx *ctx, char *out, size_t len)
{
	int rc;

	if (!strcmp(ctx->name, "LS")) {
		rc = catalog_handler(ctx, out, len);
	} else {
		struct upload_config cfg;

		k_mutex_lock(&upload_lock, K_FOREVER);
		rc = handle(ctx, &cfg, out, len);
		mbedtls_platform_zeroize(&cfg, sizeof(cfg));
		k_mutex_unlock(&upload_lock);
	}
	if (rc < 0 || (size_t)rc + 2 > len) {
		return snprintf(out, len, "{\"ok\":false,\"msg\":\"%s\"}\n",
				rc == -E2BIG ? "profiles_full" : error_name(rc));
	}
	if (!rc) {
		return snprintf(out, len, "{\"ok\":true,\"data\":{}}\n");
	}
	out[rc++] = '\n';
	out[rc] = '\0';
	return rc;
}

int upload_control_register(void)
{
	static const struct at_command commands[] = {
		{ "FWUP", AT_CMD_EXEC | AT_CMD_SET, control_handler },
		{ "OWN", AT_CMD_EXEC | AT_CMD_SET, control_handler },
		{ "CFG", AT_CMD_SET, control_handler },
		{ "NET", AT_CMD_QUERY | AT_CMD_SET, control_handler },
		{ "UP", AT_CMD_QUERY | AT_CMD_SET, control_handler },
		{ "LS", AT_CMD_QUERY | AT_CMD_SET, control_handler },
	};

	k_work_init_delayable(&clean_work, clean_secrets);
	for (int n = 0; n < ARRAY_SIZE(commands); n++) {
		int rc = at_server_register_cmd(&commands[n]);

		if (rc) {
			return rc;
		}
	}
	return 0;
}
