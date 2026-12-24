/* SPDX-License-Identifier: Apache-2.0 */
#include "upload_config.h"
#include <assert.h>
#include <errno.h>
#include <psa/crypto.h>
#include <stdio.h>
#include <string.h>
#include <unistd.h>

/* Exercise the application seal routine for authenticated legacy records.
 * The shipped API never permits constructing these retired values. */
#include "../../src/upload_store.c"

const char *fault = "";
static int retired;
static char canary[25];

int sys_csrand_get(void *p, size_t n)
{
	return psa_generate_random(p, n) == PSA_SUCCESS ? 0 : -EIO;
}

const char *config_get_wifi_sta_ssid(void)
{
	return "test,= &\xE2\x98\x83";
}

const char *config_get_wifi_sta_psk(void)
{
	memset(canary, 'x', sizeof(canary) - 1);
	return canary;
}

void config_retire_wifi_sta_creds(void)
{
	assert(!access("upload.v1", R_OK));
	retired++;
}

static void check_ciphertext(const struct upload_config *cfg)
{
	uint8_t data[sizeof(*cfg) + 30];

	assert(!upload_exact_read("/lfs/upload.v1", data, sizeof(data)));
	for (size_t i = 0; i <= sizeof(data) - 32; ++i) {
		assert(memcmp(data + i, cfg->profiles[0].password, 24));
		assert(memcmp(data + i, cfg->profiles[0].ssid, 11));
		if (cfg->hostname[0]) {
			assert(memcmp(data + i, cfg->hostname, strlen(cfg->hostname)));
		}
		if (cfg->automatic) {
			assert(memcmp(data + i, cfg->grant + GRANT_KEY, 32));
		}
	}
}

int main(int argc, char **argv)
{
	struct upload_config cfg = {0}, readback;
	uint8_t device[8] = {1, 7, 8, 2, 4, 1, 9, 2};

	assert(argc == 2);
	const char *op = argv[1];
	if (!strcmp(op, "wrong-device")) {
		device[7]++;
	}
	if (!strcmp(op, "fail-migration")) {
		fault = "sync";
	}
	int rc = upload_config_init(device);
	if (!strcmp(op, "corrupt") || !strcmp(op, "wrong-device") ||
	    !strcmp(op, "fail-migration") || !strcmp(op, "require-huk")) {
		assert(rc && !retired && upload_config_read(&cfg));
		assert(upload_config_write(&cfg));
		return 0;
	}
	assert(!rc && retired == 1 && !upload_hardware_protected());
	assert(!upload_config_read(&cfg));
	assert(!strcmp(cfg.profiles[0].ssid, config_get_wifi_sta_ssid()));
	assert(!strcmp(cfg.profiles[0].password, config_get_wifi_sta_psk()));
	check_ciphertext(&cfg);
	if (!strcmp(op, "old-size")) {
		struct sealed fixture = { .hardware = hardware };
		const size_t old = offsetof(struct upload_config, hostname);
		assert(old == 582 && cfg.count == 5 && cfg.automatic);
		cfg.flags = UPLOAD_LIVE_OFF;
		assert(!crypt_config(&fixture, &cfg, NULL, old));
		assert(!upload_atomic_write(CONFIG_PATH, &fixture, old + 30));
		return 0;
	}
	if (!strcmp(op, "save-name")) {
		assert(cfg.flags == UPLOAD_LIVE_OFF && !cfg.hostname[0] && cfg.count == 5);
		assert(cfg.grant[0] && cfg.automatic);
		strcpy(cfg.hostname, "recorder.example.test");
		cfg.grant[GRANT_ROUTE] = GRANT_ROUTE_DNS;
		assert(!upload_config_write(&cfg));
		check_ciphertext(&cfg);
		return 0;
	}
	if (!strcmp(op, "check-name")) {
		assert(cfg.flags == UPLOAD_LIVE_OFF && cfg.count == 5 && cfg.automatic);
		assert(cfg.grant[GRANT_ROUTE] == GRANT_ROUTE_DNS);
		assert(!strcmp(cfg.hostname, "recorder.example.test"));
		return 0;
	}
	if (!strcmp(op, "legacy-radio") || !strcmp(op, "invalid-radio")) {
		struct sealed fixture = { .hardware = hardware };

		assert(cfg.count == 5 && cfg.automatic && cfg.grant[0] == 1);
		cfg.flags = 1;
		cfg.automatic = !strcmp(op, "invalid-radio");
		assert(!crypt_config(&fixture, &cfg, NULL, sizeof(cfg)));
		assert(!upload_atomic_write(CONFIG_PATH, &fixture, sizeof(fixture)));
		return 0;
	}
	if (!strcmp(op, "station")) {
		assert(cfg.count == 5 && !cfg.automatic && !cfg.flags && cfg.grant[0] == 1);
		assert(!upload_config_validate(&cfg, device));
		return 0;
	}
	if (!strcmp(op, "five")) {
		assert(cfg.count == 5 && cfg.automatic && cfg.grant[0] == 1);
		assert(!upload_config_validate(&cfg, device));
		return 0;
	}
	assert(cfg.count == 1 && !cfg.automatic && !cfg.grant[0]);
	if (!strcmp(op, "one")) {
		return 0;
	}
	for (int i = 1; i < UPLOAD_NETWORKS; ++i) {
		cfg.profiles[i] = cfg.profiles[0];
		cfg.profiles[i].ssid[0] = '0' + i;
		cfg.count++;
	}
	cfg.automatic = 1;
	uint8_t *g = cfg.grant;
	g[0] = 1;
	g[GRANT_SERVER] = 192;
	g[GRANT_SERVER + 2] = 2;
	g[GRANT_SERVER + 3] = 7;
	g[GRANT_PORT] = 1;
	g[GRANT_ISSUED + 3] = 1;
	g[GRANT_EXPIRES + 3] = 2;
	memcpy(g + GRANT_DEVICE, device, 8);
	assert(!sys_csrand_get(g + GRANT_SCOPE, GRANT_SIZE - GRANT_SCOPE));
	fault = op;
	rc = upload_config_write(&cfg);
	assert(!upload_config_read(&readback));
	if (!strcmp(op, "save")) {
		assert(!rc && !memcmp(&readback, &cfg, sizeof(cfg)));
		check_ciphertext(&cfg);
	} else {
		assert(rc && readback.count == 1 && !readback.automatic);
	}
	return 0;
}
