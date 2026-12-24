/* SPDX-License-Identifier: Apache-2.0 */
/* Synthetic source only; no SD, microphone or user-file access.
 * Stdin: 32 ASCII PSK handle, 32 raw PSK bytes, 8 device, 16 scope.
 * Never accept credentials in argv, environment variables or test output. */
#include "upload_protocol.h"
#include <inttypes.h>
#include <mbedtls/platform_util.h>
#include <stdio.h>
#include <stdlib.h>
#include <string.h>
#include <errno.h>
#include <sys/resource.h>

static bool stop;
static uint32_t cancel_at;
static const uint8_t *fixture;
static uint32_t base;
struct sample {
	const uint8_t *small;
};

static bool cancelled(void) { return stop; }

static int read_at(void *ctx, uint32_t off, uint8_t *dst, size_t n)
{
	const struct sample *sample = ctx;

	if (sample->small) {
		memcpy(dst, sample->small + off, n);
	} else if (fixture) {
		memcpy(dst, fixture + base + off, n);
	} else {
		/* Reproducible fixture, independent of MTU, window and SID. */
		for (uint32_t i = 0; i < n; i++) {
			uint32_t pos = off + i;
			dst[i] = (uint8_t)(pos * 31U + pos / 113U + 17U);
		}
	}
	return 0;
}

static void progress(void *ctx, uint32_t done)
{
	const struct sample *sample = ctx;
	if (!sample->small && cancel_at && base + done >= cancel_at) {
		stop = true;
	}
}

int main(int argc, char **argv)
{
	static struct upload_dtls link;
	static struct cup_client c;
	uint8_t key[32], device[8], scope[16];
	char id[32];
	struct rusage usage;
	int rc;
	uint16_t files = 1;

	if ((argc < 8 || argc > 10) || strlen(argv[3]) != 14 ||
	    fread(id, 1, 32, stdin) != 32 || fread(key, 1, 32, stdin) != 32 ||
	    fread(device, 1, 8, stdin) != 8 || fread(scope, 1, 16, stdin) != 16) {
		return 2;
	}
	const char *sid = argv[3];
	uint32_t size = (uint32_t)strtoul(argv[4], NULL, 10);
	uint16_t payload = atoi(argv[5]);
	uint8_t window = atoi(argv[6]);
	unsigned interval = atoi(argv[7]);

	if (argc >= 9) {
		cancel_at = (uint32_t)strtoul(argv[8], NULL, 10);
	}
	if (argc == 10) {
		/* Generated fixtures only. The longer one uses five-minute SD parts. */
		files = atoi(argv[9]);
		if (!(((files == 1 || files == 2) && size == 12800U * 82U) ||
		      (files == 4 && size == 50695U * 82U))) {
			return 2;
		}
		uint8_t *pcm = malloc(size);
		if (!pcm || fread(pcm, 1, size, stdin) != size) {
			return 2;
		}
		fixture = pcm;
	}
	/* Exclude host process launch and loading stdin from the transport timer. */
	uint64_t start = cup_now_us();
	uint64_t handshake = start;
	rc = upload_dtls_open(&link, argv[1], atoi(argv[2]), id, key, cancelled);
	mbedtls_platform_zeroize(key, sizeof(key));
	if (rc) {
		fprintf(stderr, "handshake failed (%d)\n", rc);
		return 3;
	}
	uint64_t secure = cup_now_us();
	rc = cup_hello(&c, &link, device, scope, payload, window, interval, NULL);
	struct sample sample = {0};
	struct cup_source src = { .read_at = read_at, .progress = progress,
				  .ctx = &sample, .size = size };
	if (!rc) {
		char meta[180];
		src.size = snprintf(meta, sizeof(meta),
			"{\"id\":\"%.14s\",\"size\":%u,\"files\":%u,\"channels\":1,"
			"\"sample_rate\":16000,\"mode\":\"normal\",\"recording\":false}",
			sid, size, files);
		sample.small = (const uint8_t *)meta;
		rc = cup_upload(&c, sid, 0, &src);
	}
	uint32_t setup_timeouts = c.stats.timeouts;
	memset(&c.stats, 0, sizeof(c.stats));
	sample.small = NULL;
	const uint32_t part = files == 4 ? 15000U * 82U : size / files;
	for (uint16_t i = 1; !rc && i <= files; i++) {
		base = (i - 1) * part;
		src.size = i == files ? size - base : part;
		rc = cup_upload(&c, sid, i, &src);
	}
	struct cup_stats audio = c.stats;
	if (!rc) {
		const uint8_t marks[] = {'B', 'M', 'R', 'K', 1, 0, 7, 0, 0, 0};
		sample.small = marks;
		src.size = sizeof(marks);
		rc = cup_upload(&c, sid, CUP_MARKS, &src);
	}
	if (!rc) {
		rc = cup_finish(&c, sid, files, true);
	}
	uint64_t end = cup_now_us();
	upload_dtls_close(&link);
	free((void *)fixture);
	getrusage(RUSAGE_SELF, &usage);
	uint64_t rss = usage.ru_maxrss;
#ifdef __APPLE__
	rss /= 1024;
#endif
	printf("{\"result\":%d,\"new_bytes\":%u,\"resumed\":%u,"
	       "\"handshake_us\":%" PRIu64 ",\"first_us\":%" PRIu64 ","
	       "\"stable_us\":%" PRIu64 ",\"tail_us\":%" PRIu64 ",\"total_us\":%" PRIu64 ","
	       "\"sent\":%u,\"retransmits\":%u,\"polls\":%u,\"timeouts\":%u,"
	       "\"source_us\":%" PRIu64 ",\"hash_us\":%" PRIu64 ",\"write_us\":%" PRIu64 ","
	       "\"wait_us\":%" PRIu64 ",\"rtt_us\":%u,\"peak_kib\":%" PRIu64 ","
	       "\"backpressure\":%u}\n",
	       rc, rc == 0 ? audio.new_bytes : 0, audio.resumed, secure-handshake,
	       audio.first_data_us ? audio.first_data_us-start : 0,
	       audio.committed_us && audio.first_data_us ? audio.committed_us-audio.first_data_us : 0,
	       audio.last_data_us ? end-audio.last_data_us : 0, end-start, audio.sent,
	       audio.retransmits, audio.polls, setup_timeouts + c.stats.timeouts, audio.read_us, audio.hash_us,
	       audio.send_us, audio.wait_us, audio.rtt_us, rss, audio.backpressure);
	return rc ? (stop ? 7 : 5) : 0;
}
