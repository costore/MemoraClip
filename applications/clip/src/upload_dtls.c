/* SPDX-License-Identifier: Apache-2.0 */
#include "upload_dtls.h"
#include "upload_route.h"

#include <errno.h>
#include <string.h>
#include <mbedtls/net_sockets.h>
#include <mbedtls/platform_util.h>
#include <psa/crypto.h>

#ifdef __ZEPHYR__
#include <zephyr/kernel.h>
#include <zephyr/net/socket.h>
#define udp_socket zsock_socket
#define udp_connect zsock_connect
#define udp_send zsock_send
#define udp_recv zsock_recv
#define udp_close zsock_close
#define udp_poll zsock_poll
#define udp_pton zsock_inet_pton
#define udp_addrinfo zsock_addrinfo
#define udp_lookup zsock_getaddrinfo
#define udp_freeaddrinfo zsock_freeaddrinfo
#define udp_pollfd zsock_pollfd
#define POLL_READ ZSOCK_POLLIN
#else
#include <arpa/inet.h>
#include <netdb.h>
#include <poll.h>
#include <sys/socket.h>
#include <time.h>
#include <unistd.h>
#define udp_socket socket
#define udp_connect connect
#define udp_send send
#define udp_recv recv
#define udp_close close
#define udp_poll poll
#define udp_pton inet_pton
#define udp_addrinfo addrinfo
#define udp_lookup getaddrinfo
#define udp_freeaddrinfo freeaddrinfo
#define udp_pollfd pollfd
#define POLL_READ POLLIN
#endif

int64_t upload_now_ms(void)
{
#ifdef __ZEPHYR__
	return k_uptime_get();
#else
	struct timespec ts;
	clock_gettime(CLOCK_MONOTONIC, &ts);
	return (int64_t)ts.tv_sec * 1000 + ts.tv_nsec / 1000000;
#endif
}

static void timer_set(void *ctx, uint32_t intermediate, uint32_t final)
{
	struct upload_dtls *l = ctx;

	l->start = upload_now_ms();
	l->interim = intermediate;
	l->final = final;
}

static int timer_get(void *ctx)
{
	struct upload_dtls *l = ctx;
	int64_t ms = upload_now_ms() - l->start;

	if (!l->final) {
		return -1;
	}
	return ms >= l->final ? 2 : (ms >= l->interim ? 1 : 0);
}

static int random_bytes(void *ctx, unsigned char *out, size_t len)
{
	(void)ctx;
	return psa_generate_random(out, len) == PSA_SUCCESS ? 0 : MBEDTLS_ERR_SSL_INTERNAL_ERROR;
}

static int bio_send(void *ctx, const unsigned char *buf, size_t len)
{
	struct upload_dtls *l = ctx;

	if (l->cancelled()) {
		return MBEDTLS_ERR_NET_SEND_FAILED;
	}
	if (l->io) {
		int rc = l->io->send(buf, len, l->cancelled);
		return !rc ? (int)len : rc == -EAGAIN ? MBEDTLS_ERR_SSL_WANT_WRITE :
		       MBEDTLS_ERR_NET_SEND_FAILED;
	}
	int n = udp_send(l->fd, buf, len, MSG_DONTWAIT);

	if (n < 0 && (errno == EAGAIN || errno == ENOBUFS || errno == ENOMEM)) {
		return MBEDTLS_ERR_SSL_WANT_WRITE;
	}
	return n == (int)len ? n : MBEDTLS_ERR_NET_SEND_FAILED;
}

static int bio_recv(void *ctx, unsigned char *buf, size_t len, uint32_t timeout)
{
	struct upload_dtls *l = ctx;
	if (l->io) {
		int n = l->io->receive(buf, len, timeout ? timeout : 5000, l->cancelled);
		return n > 0 ? n : n == -ETIMEDOUT ? MBEDTLS_ERR_SSL_TIMEOUT :
		       MBEDTLS_ERR_NET_RECV_FAILED;
	}
	struct udp_pollfd p = { .fd = l->fd, .events = POLL_READ };
	int64_t until = upload_now_ms() + (timeout ? timeout : 5000);

	while (!l->cancelled()) {
		int64_t remaining = until - upload_now_ms();

		if (remaining <= 0) {
			return MBEDTLS_ERR_SSL_TIMEOUT;
		}
		/* Bound record-button latency even during a lost handshake flight. */
		int n = udp_poll(&p, 1, remaining > 100 ? 100 : (int)remaining);

		if (n == 0 || (n < 0 && errno == EINTR)) {
			continue;
		}
		if (n < 0 || !(p.revents & POLL_READ)) {
			break;
		}
		n = udp_recv(l->fd, buf, len, MSG_DONTWAIT);
		if (n > 0) {
			return n;
		}
		if (n < 0 && errno != EAGAIN && errno != EINTR) {
			break;
		}
	}
	return MBEDTLS_ERR_NET_RECV_FAILED;
}

void upload_dtls_close(struct upload_dtls *l)
{
	if (l->fd >= 0 || l->io) {
		/* Best effort only, never wait for the peer. Without the DTLS
		 * alert the receiver retains each idle association for 35 s. */
		if (mbedtls_ssl_is_handshake_over(&l->ssl) && !l->cancelled()) {
			(void)mbedtls_ssl_close_notify(&l->ssl);
		}
		if (l->fd >= 0) {
			udp_close(l->fd);
		}
	}
	mbedtls_ssl_free(&l->ssl);
	mbedtls_ssl_config_free(&l->config);
	mbedtls_platform_zeroize(l, sizeof(*l));
	l->fd = -1;
}

int upload_dtls_open(struct upload_dtls *l, const char *host, uint16_t port,
		     const char id[UPLOAD_ID_LEN], const uint8_t key[UPLOAD_KEY_BYTES],
		     bool (*cancelled)(void))
{
	return upload_dtls_open_on(l, host, port, id, key, cancelled, NULL);
}

/* Run before opening a Wi-Fi DTLS association, never on the audio thread.
 * Keep the chosen address for the lifetime of the connected UDP socket. */
static int resolve_peer(struct sockaddr_in *dst, const char *name)
{
	const struct udp_addrinfo hints = {
		.ai_family = AF_INET, .ai_socktype = SOCK_DGRAM, .ai_protocol = IPPROTO_UDP,
	};
	struct udp_addrinfo *answers = NULL;
	int rc = -EADDRNOTAVAIL;

	if (udp_lookup(name, NULL, &hints, &answers)) {
		return rc;
	}
	for (const struct udp_addrinfo *a = answers; a; a = a->ai_next) {
		if (a->ai_family != AF_INET || !a->ai_addr || a->ai_addrlen < sizeof(*dst)) {
			continue;
		}
		const struct sockaddr_in *peer = (const struct sockaddr_in *)a->ai_addr;
		if (upload_route_public((const uint8_t *)&peer->sin_addr)) {
			dst->sin_addr = peer->sin_addr;
			rc = 0;
			break;
		}
	}
	if (answers) {
		udp_freeaddrinfo(answers);
	}
	return rc;
}

static int prepare_peer(struct sockaddr_in *dst, const char *host, uint16_t port,
			bool via_phone, bool (*cancelled)(void))
{
	*dst = (struct sockaddr_in){ .sin_family = AF_INET, .sin_port = htons(port) };
	if (!host || !port || !cancelled) {
		return -EINVAL;
	}
	if (cancelled()) {
		return -ECANCELED;
	}
	if (udp_pton(AF_INET, host, &dst->sin_addr) == 1) {
		return 0;
	}
	if (!upload_name_valid(host, strlen(host))) {
		return -EINVAL;
	}
	if (via_phone) {
		return 0;
	}
	int rc = resolve_peer(dst, host);

	return cancelled() ? -ECANCELED : rc;
}

int upload_dtls_open_on(struct upload_dtls *l, const char *host, uint16_t port,
			const char id[UPLOAD_ID_LEN], const uint8_t key[UPLOAD_KEY_BYTES],
			bool (*cancelled)(void), const struct upload_datagrams *io)
{
	static const int suites[] = { MBEDTLS_TLS_PSK_WITH_AES_128_CCM, 0 };
	struct sockaddr_in dst;
	int rc;

	memset(l, 0, sizeof(*l));
	l->fd = -1;
	l->cancelled = cancelled;
	mbedtls_ssl_init(&l->ssl);
	mbedtls_ssl_config_init(&l->config);
	rc = prepare_peer(&dst, host, port, io != NULL, cancelled);
	if (rc) {
		goto fail;
	}
	l->io = io;
	if (!io) {
		rc = -ENETUNREACH;
		l->fd = udp_socket(AF_INET, SOCK_DGRAM, IPPROTO_UDP);
		if (l->fd < 0 || udp_connect(l->fd, (struct sockaddr *)&dst, sizeof(dst)) < 0) {
			goto fail;
		}
	}
	rc = -ENOMEM;
	if (psa_crypto_init() != PSA_SUCCESS ||
	    mbedtls_ssl_config_defaults(&l->config, MBEDTLS_SSL_IS_CLIENT,
		MBEDTLS_SSL_TRANSPORT_DATAGRAM, MBEDTLS_SSL_PRESET_DEFAULT)) {
		goto fail;
	}
	mbedtls_ssl_conf_min_tls_version(&l->config, MBEDTLS_SSL_VERSION_TLS1_2);
	mbedtls_ssl_conf_max_tls_version(&l->config, MBEDTLS_SSL_VERSION_TLS1_2);
	mbedtls_ssl_conf_rng(&l->config, random_bytes, NULL);
	mbedtls_ssl_conf_ciphersuites(&l->config, suites);
	mbedtls_ssl_conf_handshake_timeout(&l->config, 600, 4800);
	/* This suite authenticates both peers with the provisioned, target-specific
	 * PSK. No certificate suites, anonymous suites or fallback socket. */
	if (mbedtls_ssl_conf_psk(&l->config, key, UPLOAD_KEY_BYTES,
				 (const unsigned char *)id, UPLOAD_ID_LEN) ||
	    mbedtls_ssl_setup(&l->ssl, &l->config)) {
		goto fail;
	}
	mbedtls_ssl_set_timer_cb(&l->ssl, l, timer_set, timer_get);
	mbedtls_ssl_set_bio(&l->ssl, l, bio_send, NULL, bio_recv);
	mbedtls_ssl_set_mtu(&l->ssl, 1200);
	int64_t until = upload_now_ms() + 11000;

	do {
		rc = mbedtls_ssl_handshake(&l->ssl);
		if (!rc) {
			return 0;
		}
	} while ((rc == MBEDTLS_ERR_SSL_WANT_READ || rc == MBEDTLS_ERR_SSL_WANT_WRITE) &&
		 upload_now_ms() < until && !cancelled());
	if (rc == MBEDTLS_ERR_SSL_TIMEOUT || rc == MBEDTLS_ERR_NET_RECV_FAILED) {
		rc = -ETIMEDOUT;
	} else {
		rc = rc == MBEDTLS_ERR_SSL_ALLOC_FAILED ? -ENOMEM : -EACCES;
	}
fail:
	upload_dtls_close(l);
	return cancelled && cancelled() ? -ECANCELED : rc;
}

int upload_dtls_send(struct upload_dtls *l, const void *buf, size_t len)
{
	if (len == 0 || len > UPLOAD_MAX_PACKET) {
		return -EMSGSIZE;
	}
	int n = mbedtls_ssl_write(&l->ssl, buf, len);

	if (n == MBEDTLS_ERR_SSL_WANT_WRITE) {
		return -EAGAIN;
	}
	return n == (int)len ? 0 : -EIO;
}

int upload_dtls_recv(struct upload_dtls *l, void *buf, size_t len, uint32_t wait_ms)
{
	mbedtls_ssl_conf_read_timeout(&l->config, wait_ms);
	int rc = mbedtls_ssl_read(&l->ssl, buf, len);

	if (rc == MBEDTLS_ERR_SSL_TIMEOUT || rc == MBEDTLS_ERR_SSL_WANT_READ) {
		return -ETIMEDOUT;
	}
	return rc > 0 ? rc : -EIO;
}
