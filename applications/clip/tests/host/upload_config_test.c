/* SPDX-License-Identifier: Apache-2.0 */
#include "upload_config.h"
#include "upload_route.h"
#include <assert.h>
#include <errno.h>
#include <stdio.h>
#include <string.h>

static const uint8_t device[8] = {'T', 'E', 'S', 'T', 'O', 'N', 'L', 'Y'};

static int save(struct upload_config *c, const char *ssid, const char *key)
{
	size_t l = strlen(ssid), k = strlen(key);
	uint8_t data[128];

	assert(1 + l + k <= sizeof(data));
	data[0] = l;
	memcpy(data + 1, ssid, l);
	memcpy(data + 1 + l, key, k);
	return upload_profile_set(c, data, l + k + 1, NULL);
}

static void profiles(void)
{
	struct upload_config c = { .version = 1 };
	assert(!upload_config_validate(&c, device));
	assert(!upload_import_legacy(&c, "", ""));
	assert(c.count == 0);
	assert(upload_profile_delete(&c, 0) == -EINVAL);
	assert(upload_profile_move(&c, 0, 0) == -EINVAL);
	assert(!upload_import_legacy(&c, "legacy", ""));
	assert(!upload_profile_joinable(&c.profiles[0]));
	assert(c.count == 1);
	assert(!upload_config_validate(&c, device));
	assert(upload_import_legacy(&c, "duplicate", "") == -EINVAL);
	assert(!save(&c, "legacy", "00000000"));
	assert(c.count == 1);
	assert(save(&c, "x", "1234567") == -EINVAL);
	assert(save(&c, "", "12345678") == -EINVAL);
	assert(save(&c, "012345678901234567890123456789012", "12345678") == -EINVAL);
	assert(!save(&c, "热点=,\"\r\n", "Test,\r\n\"=\\"));
	assert(!strcmp(c.profiles[1].ssid, "热点=,\"\r\n"));
	assert(!save(&c, "three", "33333333"));
	assert(!save(&c, "four", "44444444"));
	assert(!save(&c, "five", "55555555"));
	assert(c.count == 5 && !upload_config_validate(&c, device));
	struct upload_config old = c;
	assert(save(&c, "six", "66666666") == -ENOSPC);
	assert(memcmp(&c, &old, sizeof(c)) == 0);
	assert(!save(&c, "five", "55555556"));
	assert(c.count == 5 && !strcmp(c.profiles[4].password, "55555556"));
	assert(!upload_profile_move(&c, 4, 0));
	assert(!strcmp(c.profiles[0].ssid, "five"));
	assert(!strcmp(c.profiles[1].ssid, "legacy"));
	assert(!upload_profile_move(&c, 1, 4));
	assert(!strcmp(c.profiles[4].ssid, "legacy"));
	assert(!upload_profile_move(&c, 0, 0));
	assert(upload_profile_move(&c, 5, 0) == -EINVAL);
	c.profiles[4] = c.profiles[2];
	assert(upload_config_validate(&c, device) == -EINVAL);
	while (c.count) {
		assert(!upload_profile_delete(&c, 0));
	}
	struct upload_config empty = { .version = 1 };
	assert(!memcmp(&c, &empty, sizeof(c)));
}

static void cleared(const struct upload_stage *stage)
{
	const struct upload_stage empty = {0};
	assert(!memcmp(stage, &empty, sizeof(empty)));
}

static void open_network(void)
{
	struct upload_stage stage = {0};
	struct upload_config c = { .version = 1 };
	assert(sizeof(struct upload_profile) == 98);
	assert(upload_stage_feed(&stage, 7, 10, "B,H,1") == -EINVAL);
	assert(!upload_stage_feed(&stage, 7, 10, "B,H,2"));
	assert(!upload_stage_feed(&stage, 7, 11, "D,0,0130"));
	assert(upload_stage_feed(&stage, 7, 12, "C") == 1);
	assert(!upload_profile_set(&c, stage.data, stage.expected, NULL));
	assert(c.count == 1 && !strcmp(c.profiles[0].ssid, "0"));
	assert(c.profiles[0].open && !c.profiles[0].password[0]);
	assert(upload_profile_joinable(&c.profiles[0]));
	assert(!upload_config_validate(&c, device));
	assert(!save(&c, "0", "11111111"));
	assert(!c.profiles[0].open);
	assert(save(&c, "0", "short") == -EINVAL);
	assert(!c.profiles[0].open && !strcmp(c.profiles[0].password, "11111111"));
	assert(!save(&c, "cafe", ""));
	assert(!upload_profile_move(&c, 1, 0));
	assert(c.profiles[0].open && !c.profiles[1].open);
	c.profiles[0].password[0] = 'x';
	assert(upload_config_validate(&c, device) == -EINVAL);
	assert(!save(&c, "cafe", ""));
	c.profiles[0].open = 2;
	assert(upload_config_validate(&c, device) == -EINVAL);
	puts("PASS explicitly open networks, short SSID, priority, WPA2 validation");
}

static void staging(void)
{
	struct upload_stage stage = {0};
	struct upload_config c = { .version = 1 };
	uint8_t bytes[96];
	memset(bytes, 'z', sizeof(bytes));
	bytes[0] = 32;
	assert(!upload_stage_feed(&stage, 7, 10, "B,H,96"));
	for (unsigned i = 0; i < sizeof(bytes); i += 3) {
		char line[16];
		int len = snprintf(line, sizeof(line), "D,%u,%02x%02x%02x", i,
				   bytes[i], bytes[i+1], bytes[i+2]);
		/* Entire AT command + CRLF fits a 20-byte ATT payload. */
		assert(len > 0 && len + 7 + 2 <= 20);
		assert(!upload_stage_feed(&stage, 7, 20 + i, line));
		assert(c.count == 0);
	}
	assert(upload_stage_feed(&stage, 7, 120, "C") == 1);
	assert(stage.received == 96 && !memcmp(stage.data, bytes, 96));
	assert(!upload_profile_set(&c, stage.data, stage.expected, NULL));
	assert(c.count == 1 && strlen(c.profiles[0].ssid) == 32 &&
	       strlen(c.profiles[0].password) == 63);
	upload_stage_clear(&stage);
	cleared(&stage);
	const struct upload_config old = c;
	const char *bad[] = { "D,1,03", "D,0,0", "D,0,gg", "D,0,",
		"D,0,000102030405060708090a", "D,-1,00", "C", "" };
	for (unsigned i = 0; i < sizeof(bad)/sizeof(bad[0]); i++) {
		assert(!upload_stage_feed(&stage, 7, 1, "B,H,10"));
		assert(upload_stage_feed(&stage, 7, 2, bad[i]) < 0);
		cleared(&stage);
	}
	assert(upload_stage_feed(&stage, 7, 1, "B,T,87") == -EINVAL);
	assert(upload_stage_feed(&stage, 7, 1, "B,T,342") == -EINVAL);
	assert(!upload_stage_feed(&stage, 7, 1, "B,T,341"));
	for (unsigned i = 0; i < 341; ++i) {
		char line[16];
		snprintf(line, sizeof(line), "D,%u,%02x", i, i == GRANT_ROUTE ? 2 :
			 (i >= 88 && (i - 88) % 64 == 63) ? '.' : 'a');
		assert(!upload_stage_feed(&stage, 7, 2, line));
	}
	assert(upload_stage_feed(&stage, 7, 3, "C") == 1);
	assert(stage.received == stage.expected);
	upload_stage_clear(&stage);
	cleared(&stage);
	assert(upload_stage_feed(&stage, 7, 1, "B,N,32") == -EINVAL);
	assert(upload_stage_feed(&stage, 7, 1, "B,N,286") == -EINVAL);
	assert(!upload_stage_feed(&stage, 7, 1, "B,N,49"));
	assert(!upload_stage_feed(&stage, 7, 2, "D,0,617070"));
	assert(upload_stage_feed(&stage, 8, 3, "C") == -ETIMEDOUT);
	cleared(&stage);
	assert(upload_stage_feed(&stage, 7, 1, "B,R,119") == -EINVAL);
	assert(upload_stage_feed(&stage, 7, 1, "B,R,121") == -EINVAL);
	assert(!upload_stage_feed(&stage, 7, 1, "B,R,120"));
	assert(stage.kind == 'R' && stage.expected == 120);
	upload_stage_clear(&stage);
	assert(upload_stage_feed(&stage, 7, 1, "B,H,97") == -EINVAL);
	assert(upload_stage_feed(&stage, 0, 1, "B,H,10") < 0);
	assert(!upload_stage_feed(&stage, 7, 1, "B,T,88"));
	assert(!upload_stage_feed(&stage, 7, 2, "D,0,012345"));
	assert(upload_stage_feed(&stage, 8, 3, "D,3,67") == -ETIMEDOUT);
	cleared(&stage);
	assert(!upload_stage_feed(&stage, 7, 1, "B,H,10"));
	assert(!upload_stage_feed(&stage, 7, 2, "D,0,01583132333435363738"));
	assert(upload_stage_feed(&stage, 7, 60001, "C") == -ETIMEDOUT);
	cleared(&stage);
	assert(!memcmp(&c, &old, sizeof(c)));
}

static void grants(void)
{
	struct upload_config c = { .version = 1, .automatic = 1 };
	uint8_t *g = c.grant;
	assert(upload_config_validate(&c, device) < 0);
	g[0] = 1;
	g[GRANT_SERVER] = 192;
	g[GRANT_SERVER + 2] = 2;
	g[GRANT_SERVER + 3] = 1;
	g[GRANT_PORT + 1] = 1;
	g[GRANT_ISSUED + 3] = 1;
	g[GRANT_EXPIRES + 3] = 2;
	memcpy(g + GRANT_DEVICE, device, 8);
	g[GRANT_SCOPE] = 1;
	g[GRANT_HANDLE] = 2;
	g[GRANT_KEY] = 3;
	assert(!upload_config_validate(&c, device));
	g[GRANT_ROUTE] = GRANT_ROUTE_IPV4;
	assert(!upload_config_validate(&c, device));
	g[GRANT_PORT] = 443 >> 8;
	g[GRANT_PORT + 1] = 443 & 0xff;
	assert(!upload_config_validate(&c, device));
	assert(!upload_route_name(&c));
	g[GRANT_ROUTE] = GRANT_ROUTE_DNS;
	assert(upload_config_validate(&c, device) == -EINVAL);
	strcpy(c.hostname, "voice.example.test");
	assert(!upload_config_validate(&c, device));
	assert(!strcmp(upload_route_name(&c), "voice.example.test"));
	g[GRANT_SERVER] = 254;
	assert(!upload_config_validate(&c, device));
	g[GRANT_SERVER] = 0;
	assert(!upload_config_validate(&c, device));
	memset(g + GRANT_SERVER, 0, 4);
	assert(upload_config_validate(&c, device) == -EINVAL);
	memcpy(g + GRANT_SERVER, (const uint8_t[]){ 192, 0, 2, 1 }, 4);
	g[GRANT_ROUTE] = GRANT_ROUTE_IPV4;
	assert(upload_config_validate(&c, device) == -EINVAL);
	memset(c.hostname, 0, sizeof(c.hostname));
	g[GRANT_ROUTE] = 0;
	assert(!strcmp(upload_route_name(&c), "clip.costore.cc"));
	g[GRANT_PORT] = 0;
	g[GRANT_PORT + 1] = 1;
	assert(!upload_route_name(&c));
	const unsigned invalid[] = { 0, GRANT_SERVER, GRANT_PORT + 1,
		GRANT_ISSUED + 3, GRANT_EXPIRES + 3, GRANT_DEVICE, GRANT_SCOPE,
		GRANT_HANDLE, GRANT_KEY };
	for (unsigned j = 0; j < sizeof(invalid)/sizeof(invalid[0]); j++) {
		unsigned i = invalid[j];
		uint8_t before = g[i];
		g[i] = 0;
		assert(upload_config_validate(&c, device) == -EINVAL);
		g[i] = before;
	}
	uint32_t expires = 1U + 365U * 86400U;
	for (unsigned i = 0; i < 4; i++) {
		g[GRANT_EXPIRES + i] = (uint8_t)(expires >> (24 - i * 8));
	}
	assert(!upload_config_validate(&c, device));
	g[GRANT_EXPIRES + 3]++;
	assert(upload_config_validate(&c, device) == -EINVAL);
	g[GRANT_EXPIRES + 3]--;
	g[GRANT_SERVER] = 127;
	assert(upload_config_validate(&c, device) < 0);
}

int main(void)
{
	const char *invalid[] = {"", ".a", "a.", "-a", "a-", "a-.b", "a..b",
				 "a_b", "a:443", "127.0.0.1", "a/b", "a\nb", "a\"b"};
	for (unsigned i = 0; i < sizeof(invalid) / sizeof(invalid[0]); ++i) {
		assert(!upload_name_valid(invalid[i], strlen(invalid[i])));
	}
	assert(!upload_name_valid("x\0.y", 4));
	assert(upload_name_valid("a-2.example", 11));
	char long_label[64];
	memset(long_label, 'a', sizeof(long_label));
	assert(!upload_name_valid(long_label, sizeof(long_label)));
	assert(upload_route_public((const uint8_t[]){8, 8, 8, 8}));
	const uint8_t local[][4] = {{0}, {10}, {100, 64}, {127}, {169, 254}, {172, 16},
				    {192, 168}, {224}, {255, 255, 255, 255}};
	for (size_t i = 0; i < sizeof(local) / sizeof(local[0]); ++i) {
		assert(!upload_route_public(local[i]));
	}
	struct upload_stage removed = {0};
	assert(upload_stage_feed(&removed, 7, 1, "B,P,64") == -EINVAL);
	profiles();
	open_network();
	staging();
	grants();
	puts("PASS profiles (0/1/5/6), priority, migration, staging, interruption, grant checks");
	return 0;
}
