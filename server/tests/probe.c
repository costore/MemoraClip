/* SPDX-License-Identifier: Apache-2.0 */
#include "upload_dtls.h"
#include <mbedtls/platform.h>
#include <stdio.h>
#include <stdlib.h>
#include <string.h>

static size_t used, peak;
static void *count_calloc(size_t count, size_t size)
{
	if (!count || size > (SIZE_MAX - sizeof(max_align_t)) / count) return NULL;
	size_t len = size * count;
	max_align_t *p = calloc(1, sizeof(*p) + len);
	if (!p) return NULL;
	memcpy(p, &len, sizeof(len));
	used += len;
	if (used > peak) peak = used;
	return p + 1;
}
static void count_free(void *p)
{
	if (!p) return;
	max_align_t *head = (max_align_t *)p - 1;
	size_t len;
	memcpy(&len, head, sizeof(len));
	used -= len;
	free(head);
}
static bool cancelled(void) { return false; }

int main(int argc, char **argv)
{
	static struct upload_dtls l;
	uint8_t packet[UPLOAD_MAX_PACKET], reply[UPLOAD_MAX_PACKET], key[32];
	char id[32];
	if (argc != 3 || fread(id, 1, 32, stdin) != 32 || fread(key, 1, 32, stdin) != 32) return 2;
	mbedtls_platform_set_calloc_free(count_calloc, count_free);
	int64_t start = upload_now_ms();
	int r = upload_dtls_open(&l, argv[1], atoi(argv[2]), id, key, cancelled);
	if (r) { fprintf(stderr, "DTLS handshake failed (%d)\n", r); return 3; }
	printf("handshake_ms=%lld allocator_peak=%zu link_struct=%zu\n",
	       (long long)(upload_now_ms() - start), peak, sizeof(l));
	memset(packet, 0xa5, sizeof(packet));
	if (upload_dtls_send(&l, packet, sizeof(packet)) ||
	    upload_dtls_recv(&l, reply, sizeof(reply), 2500) != sizeof(packet) ||
	    memcmp(reply, packet, sizeof(packet))) return 4;
	upload_dtls_close(&l);
	return 0;
}
