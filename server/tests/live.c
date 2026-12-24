/* SPDX-License-Identifier: Apache-2.0 */
/* Stdin begins with the same ephemeral synthetic grant as sample.c.
 * Use the full wire batch by default. --capture follows the recorder's
 * actual cadence. Keep DTLS open until EOF for preview consumers. */
#include "live_audio.h"
#include <errno.h>
#include <inttypes.h>
#include <mbedtls/platform_util.h>
#include <stdio.h>
#include <stdlib.h>
#include <string.h>

static bool cancelled(void) { return false; }

int main(int argc, char **argv)
{
	static struct upload_dtls link;
	static struct cup_client c;
	static uint8_t burst[CUP_LIVE_FRAME * CUP_LIVE_FRAMES];
	uint8_t key[32], device[8], scope[16];
	char id[32];
	bool activate_only = argc == 5 && !strcmp(argv[4], "--activate");
	bool sparse = argc == 5 && !strcmp(argv[4], "--sparse");
	bool capture = sparse || (argc == 5 && !strcmp(argv[4], "--capture"));
	const size_t batch = capture ? LIVE_BATCH_FRAMES * CUP_LIVE_FRAME : sizeof(burst);
	if ((argc != 4 && !activate_only && !capture) || strlen(argv[3]) != 14 ||
	    fread(id, 1, 32, stdin) != 32 || fread(key, 1, 32, stdin) != 32 ||
	    fread(device, 1, 8, stdin) != 8 || fread(scope, 1, 16, stdin) != 16) {
		return 2;
	}
	const char *sid = argv[3];
	uint64_t start = cup_now_us();
	int rc = upload_dtls_open(&link, argv[1], atoi(argv[2]), id, key, cancelled);
	mbedtls_platform_zeroize(key, sizeof(key));
	if (rc) {
		return 3;
	}
	uint64_t secure = cup_now_us();
	rc = cup_hello(&c, &link, device, scope, 1056, 8, 1000, NULL);
	if (activate_only) {
		upload_dtls_close(&link);
		return rc ? 4 : 0;
	}
	if (!rc) {
		rc = cup_live_open(&c, sid);
	}
	printf("{\"open\":%d,\"handshake_us\":%" PRIu64 ",\"setup_us\":%" PRIu64 "}\n",
	       rc, secure - start, cup_now_us() - start);
	fflush(stdout);
	memset(&c.stats, 0, sizeof(c.stats));
	uint32_t first = 1;
	while (!rc) {
		size_t n = fread(burst, 1, batch, stdin);
		if (!n && feof(stdin)) {
			rc = cup_live_close(&c, sid);
			break;
		}
		if (!n || n % CUP_LIVE_FRAME) {
			rc = -EINVAL;
			break;
		}
		/* Missing capture slots still consume their original frame numbers.
		 * In this synthetic fixture only, zero frames at the front of a
		 * batch simulate a delayed producer without sending filler audio. */
		size_t skip = 0;
		while (sparse && skip < n && !burst[skip]) {
			skip += CUP_LIVE_FRAME;
		}
		first += skip / CUP_LIVE_FRAME;
		n -= skip;
		if (!n) {
			continue;
		}
		uint16_t confirmed;
		uint64_t begin = cup_now_us();
		rc = cup_live_send(&c, sid, first, burst + skip, n / CUP_LIVE_FRAME, &confirmed);
		printf("{\"first\":%u,\"rc\":%d,\"confirmed\":%u,\"ack_us\":%" PRIu64
		       ",\"sent\":%u,\"polls\":%u,\"retransmits\":%u,\"timeouts\":%u}\n",
		       first, rc, confirmed, cup_now_us() - begin, c.stats.sent, c.stats.polls,
		       c.stats.retransmits, c.stats.timeouts);
		fflush(stdout);
		first += n / CUP_LIVE_FRAME;
		if (rc == -ENODATA || rc == -ETIMEDOUT) {
			rc = 0;
		}
	}
	upload_dtls_close(&link);
	return rc ? 4 : 0;
}
