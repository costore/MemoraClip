/* SPDX-License-Identifier: Apache-2.0 */
#ifndef CLIP_UPLOAD_DTLS_H
#define CLIP_UPLOAD_DTLS_H

#include <stdbool.h>
#include <stdint.h>
#include <mbedtls/ssl.h>

#define UPLOAD_KEY_BYTES 32
#define UPLOAD_ID_LEN 32
#define UPLOAD_MAX_PACKET 1152

/* The same PSK handshake and record layer run over either datagram path. */
struct upload_datagrams {
	int (*send)(const uint8_t *, size_t, bool (*)(void));
	int (*receive)(uint8_t *, size_t, uint32_t, bool (*)(void));
};

struct upload_dtls {
	mbedtls_ssl_context ssl;
	mbedtls_ssl_config config;
	int fd;
	const struct upload_datagrams *io;
	int64_t start;
	uint32_t interim, final;
	bool (*cancelled)(void);
};

int upload_dtls_open(struct upload_dtls *link, const char *host, uint16_t port,
		     const char id[UPLOAD_ID_LEN], const uint8_t key[UPLOAD_KEY_BYTES],
		     bool (*cancelled)(void));
int upload_dtls_open_on(struct upload_dtls *link, const char *host, uint16_t port,
			const char id[UPLOAD_ID_LEN], const uint8_t key[UPLOAD_KEY_BYTES],
			bool (*cancelled)(void), const struct upload_datagrams *io);
int upload_dtls_send(struct upload_dtls *link, const void *buf, size_t len);
int upload_dtls_recv(struct upload_dtls *link, void *buf, size_t len, uint32_t wait_ms);
void upload_dtls_close(struct upload_dtls *link);
int64_t upload_now_ms(void);
#endif
