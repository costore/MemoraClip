/* SPDX-License-Identifier: Apache-2.0 */
#include "upload_protocol.h"
#include <errno.h>
#include <string.h>
#include <psa/crypto.h>
#ifdef __ZEPHYR__
#include <zephyr/kernel.h>
#else
#include <time.h>
#endif

enum operation {
	HELLO = 1, BEGIN, DATA, POLL, COMMIT, FINISH,
	LIVE_OPEN = 16, LIVE_DATA, LIVE_POLL, LIVE_CLOSE
};
enum response { PARTIAL, STORED, INVALID, EXPIRED, REVOKED, HASH_ERROR, CONFLICT, IO_ERROR };
struct ack {
	uint32_t first;
	uint32_t mask;
	bool stored;
};

uint64_t cup_now_us(void)
{
#ifdef __ZEPHYR__
	return k_ticks_to_us_floor64(k_uptime_ticks());
#else
	struct timespec t;
	clock_gettime(CLOCK_MONOTONIC, &t);
	return (uint64_t)t.tv_sec * 1000000 + t.tv_nsec / 1000;
#endif
}

static void pace(uint32_t us)
{
	if (!us) {
		return;
	}
#ifdef __ZEPHYR__
	k_usleep(us);
#else
	struct timespec dt = { .tv_sec = us / 1000000, .tv_nsec = (us % 1000000) * 1000 };
	nanosleep(&dt, NULL);
#endif
}

static void put16(uint8_t *p, uint16_t v)
{
	p[0] = v >> 8;
	p[1] = v;
}

static void put32(uint8_t *p, uint32_t v)
{
	put16(p, v >> 16);
	put16(p + 2, v);
}

static uint32_t get32(const uint8_t *p)
{
	return ((uint32_t)p[0] << 24) | ((uint32_t)p[1] << 16) |
	       ((uint32_t)p[2] << 8) | p[3];
}

static uint32_t lesser(uint32_t a, uint32_t b)
{
	return a < b ? a : b;
}

static void prepare(struct cup_client *c, const char *sid, uint16_t index, uint32_t total)
{
	c->packet[0] = 1;
	memcpy(c->packet + 6, sid, 14);
	put16(c->packet + 20, index);
	put32(c->packet + 26, total);
}

static void back_off(struct cup_client *c)
{
	c->window = (c->window + 1) / 2;
}

static int send_frame(struct cup_client *c, enum operation op, uint32_t off, uint16_t len)
{
	uint64_t started = cup_now_us();
	uint8_t *p = c->packet;
	int rc;

	p[1] = op;
	put32(p + 2, ++c->request);
	put32(p + 22, off);
	put16(p + 30, len);

	for (unsigned i = 0; ; ++i) {
		if (c->link->cancelled()) {
			return -ECANCELED;
		}
		rc = upload_dtls_send(c->link, p, CUP_HEADER + len);
		if (rc != -EAGAIN || i >= 20) {
			break;
		}
		/* WANT_WRITE must be retried with the identical buffer and length. */
		c->stats.backpressure++;
		back_off(c);
		pace(lesser(20000, (i + 1) * 1000));
	}
	c->stats.send_us += cup_now_us() - started;
	return rc;
}

static int response_code(uint8_t status)
{
	switch (status) {
	case PARTIAL:
	case STORED:
		return 0;
	case EXPIRED:
		return -ETIME;
	case REVOKED:
		return -EACCES;
	case HASH_ERROR:
		return -EBADMSG;
	case CONFLICT:
		return -EEXIST;
	case IO_ERROR:
		return -EIO;
	default:
		return -EPROTO;
	}
}

/* A control request is idempotent. Ignore late, stale or unrelated ACKs.
 * A missing poll ACK reissues the poll, not the entire data window. */
static int ask(struct cup_client *c, enum operation op, uint16_t len, struct ack *ack)
{
	uint8_t reply[CUP_HEADER + 6];
	uint32_t total = get32(c->packet + 26);

	const bool timely = op == LIVE_POLL || op == LIVE_CLOSE;
	for (unsigned retry = 0; retry < (timely ? 2U : 6U); retry++) {
		uint64_t start = cup_now_us();
		uint32_t wait = lesser(timely ? 220 : 2400, c->rto_ms << retry);
		int rc = send_frame(c, op, 0, len);

		if (rc) {
			return rc;
		}
		if (op == POLL || op == LIVE_POLL) {
			c->stats.polls++;
		}
		int64_t deadline = upload_now_ms() + wait;

		for (;;) {
			int64_t remaining = deadline - upload_now_ms();

			if (remaining <= 0) {
				break;
			}
			if (c->link->cancelled()) {
				return -ECANCELED;
			}
			int n = upload_dtls_recv(c->link, reply, sizeof(reply), remaining);

			if (n == -ETIMEDOUT) {
				break;
			}
			if (n < 0) {
				return n;
			}
			if (n != CUP_HEADER + 5 || reply[0] != 1 || reply[1] != (op | 0x80) ||
			    memcmp(reply + 2, c->packet + 2, 20) ||
			    get32(reply + 26) != total || reply[30] || reply[31] != 5) {
				continue;
			}
			rc = response_code(reply[CUP_HEADER]);
			if (rc) {
				return rc;
			}
			uint32_t elapsed = (uint32_t)(cup_now_us() - start);

			c->stats.wait_us += elapsed;
			if (retry == 0 && (op == POLL || op == HELLO || op == LIVE_POLL)) {
				uint32_t rtt = c->stats.rtt_us;

				c->stats.rtt_us = rtt ? (7 * rtt + elapsed) / 8 : elapsed;
				c->rto_ms = lesser(1500, 120 + c->stats.rtt_us / 250);
			}
			ack->first = get32(reply + 22);
			ack->mask = get32(reply + CUP_HEADER + 1);
			ack->stored = reply[CUP_HEADER] == STORED;
			if (op >= LIVE_OPEN && (ack->stored || ack->first)) {
				return -EPROTO;
			}
			if (ack->first > total ||
			    (ack->first < total && ack->first % c->payload) ||
			    (ack->stored && ack->first != total)) {
				return -EPROTO;
			}
			return 0;
		}
		c->stats.wait_us += cup_now_us() - start;
		c->stats.timeouts++;
		back_off(c);
	}
	return -ETIMEDOUT;
}

int cup_hello(struct cup_client *c, struct upload_dtls *link, const uint8_t device[8],
	      const uint8_t scope[16], uint16_t payload, uint8_t window,
	      uint32_t interval_us, uint32_t *server_time)
{
	struct ack a;
	if (payload < 256 || payload > CUP_MAX_DATA || !window || window > CUP_MAX_WINDOW ||
	    interval_us > 100000) {
		return -EINVAL;
	}
	memset(c, 0, sizeof(*c));
	c->link = link;
	c->payload = payload;
	c->limit = window;
	c->window = lesser(8, window);
	c->interval_us = interval_us;
	c->rto_ms = 700;
	prepare(c, "00000000000000", 0, 0);
	memcpy(c->packet + CUP_HEADER, device, 8);
	memcpy(c->packet + CUP_HEADER + 8, scope, 16);
	int rc = ask(c, HELLO, 24, &a);

	if (!rc && server_time) {
		*server_time = a.mask;
	}
	return rc;
}

int cup_live_open(struct cup_client *c, const char session[14])
{
	static const uint8_t format[] = {
		1, 1, 0x3e, 0x80, 20, CUP_LIVE_FRAMES, CUP_LIVE_PACKET, 0
	};
	struct ack a;

	prepare(c, session, 0, 0);
	memcpy(c->packet + CUP_HEADER, format, sizeof(format));
	return ask(c, LIVE_OPEN, sizeof(format), &a);
}

/* One poll per burst and at most one selective repair pass. Neither a
 * missing burst nor a live ACK can ever advance the durable file queue. */
int cup_live_send(struct cup_client *c, const char session[14], uint32_t first,
		  const uint8_t *frames, uint16_t count, uint16_t *confirmed)
{
	_Static_assert(CUP_LIVE_PACKET * CUP_LIVE_FRAME <= CUP_MAX_DATA, "live MTU");
	struct ack a = {0};
	uint64_t start = cup_now_us();

	*confirmed = 0;
	if (!first || first > INT32_MAX || !count || count > CUP_LIVE_FRAMES) {
		return -EINVAL;
	}
	prepare(c, session, count, first);
	uint32_t packets = (count + CUP_LIVE_PACKET - 1) / CUP_LIVE_PACKET;
	uint32_t full = (1U << packets) - 1U;

	for (unsigned pass = 0; pass < 2; pass++) {
		for (uint32_t i = 0; i < packets; i++) {
			if (a.mask & (1U << i)) {
				continue;
			}
			if (cup_now_us() - start > 500000) {
				return -ETIMEDOUT;
			}
			uint32_t off = i * CUP_LIVE_PACKET;
			uint16_t len = lesser(CUP_LIVE_PACKET, count - off) * CUP_LIVE_FRAME;

			memcpy(c->packet + CUP_HEADER, frames + off * CUP_LIVE_FRAME, len);
			int rc = send_frame(c, LIVE_DATA, off, len);

			if (rc) {
				return rc;
			}
			c->stats.sent++;
			c->stats.retransmits += pass;
			pace(lesser(c->interval_us, 2000));
		}
		uint32_t prior = a.mask;
		int rc = ask(c, LIVE_POLL, 0, &a);

		if (rc) {
			return rc;
		}
		if ((a.mask & ~full) || (a.mask & prior) != prior) {
			return -EPROTO;
		}
		for (uint32_t i = 0; i < packets; i++) {
			if ((a.mask ^ prior) & (1U << i)) {
				*confirmed += lesser(CUP_LIVE_PACKET, count - i * CUP_LIVE_PACKET);
			}
		}
		if (a.mask == full) {
			return 0;
		}
	}
	return -ENODATA;
}

int cup_live_close(struct cup_client *c, const char session[14])
{
	struct ack a;

	prepare(c, session, 0, 0);
	return ask(c, LIVE_CLOSE, 0, &a);
}

static int read_part(struct cup_client *c, const struct cup_source *src,
		     uint32_t off, uint32_t n)
{
	if (c->link->cancelled()) {
		return -ECANCELED;
	}
	uint64_t start = cup_now_us();
	int rc = src->read_at(src->ctx, off, c->packet + CUP_HEADER, n);

	c->stats.read_us += cup_now_us() - start;
	if (!rc) {
		c->stats.read_bytes += n;
	}
	return rc;
}

/* Hash in a separate streaming pass. The same single datagram buffer is reused
 * for every block. SACK retransmissions reread just the missing SD offsets. */
static int digest(struct cup_client *c, const struct cup_source *src)
{
	psa_hash_operation_t ctx = PSA_HASH_OPERATION_INIT;
	size_t length = 0;
	uint32_t off = 0;
	int rc = -EIO;

	if (psa_hash_setup(&ctx, PSA_ALG_SHA_256) != PSA_SUCCESS) {
		return -EIO;
	}
	while (off < src->size) {
		uint32_t n = lesser(CUP_MAX_DATA, src->size - off);
		rc = read_part(c, src, off, n);
		if (rc) {
			goto done;
		}
		uint64_t start = cup_now_us();
		rc = -EIO;
		if (psa_hash_update(&ctx, c->packet + CUP_HEADER, n) != PSA_SUCCESS) {
			goto done;
		}
		c->stats.hash_us += cup_now_us() - start;
		off += n;
	}
	if (psa_hash_finish(&ctx, c->packet + CUP_HEADER, 32, &length) == PSA_SUCCESS &&
	    length == 32) {
		rc = 0;
	}
done:
	psa_hash_abort(&ctx);
	return rc;
}

static int file_request(struct cup_client *c, const char session[14], uint16_t index,
			const struct cup_source *src, bool verify_only)
{
	struct ack ack;
	uint32_t high, stalls = 0;

	if (!src->size || src->size > (64U << 20) || (index > 9999 && index != CUP_MARKS)) {
		return -EINVAL;
	}
	prepare(c, session, index, src->size);
	int rc = digest(c, src);

	if (rc) {
		return rc;
	}
	put16(c->packet + CUP_HEADER + 32, c->payload);
	rc = ask(c, BEGIN, 34, &ack);
	if (rc) {
		return rc;
	}
	if (verify_only) {
		/* BEGIN carries the SHA-256 of the exact bytes just read from SD.
		 * An incomplete, new or conflicting server copy is never permission
		 * to unlink files or send audio during a cleanup retry. */
		return ack.stored && ack.first == src->size && !ack.mask ? 0 : -EBADMSG;
	}
	/* BEGIN reports only the prefix and the next 32 blocks. A live
	 * recording can also have large cached runs beyond this first gap. */
	high = ack.first;
	uint32_t resumed = high;
	if (ack.mask & 1U) {
		return -EPROTO;
	}
	for (unsigned i = 1; i < CUP_MAX_WINDOW; ++i) {
		if (ack.mask & (1U << i)) {
			uint32_t offset = high + i * c->payload;

			if (offset >= src->size) {
				return -EPROTO;
			}
			resumed += lesser(c->payload, src->size - offset);
		}
	}
	if (index && index != CUP_MARKS) {
		c->stats.resumed += resumed;
	}
	if (ack.first && src->progress) {
		src->progress(src->ctx, ack.first);
	}
	if (ack.stored) {
		return 0;
	}
	uint32_t new_bytes = 0;

	while (ack.first < src->size) {
		uint32_t start = ack.first;
		bool gap = false;
		unsigned span = c->window;

		for (unsigned i = 0; i < span; i++) {
			uint32_t off = start + i * c->payload;

			if (off >= src->size) {
				break;
			}
			if (ack.mask & (1U << i)) {
				continue;
			}
			uint32_t n = lesser(c->payload, src->size - off);

			rc = read_part(c, src, off, n);
			if (rc) {
				return rc;
			}
			if (off < high) {
				c->stats.retransmits++;
				gap = true;
			}
			if (c->stats.first_data_us == 0) {
				c->stats.first_data_us = cup_now_us();
			}
			rc = send_frame(c, DATA, off, n);
			if (rc) {
				return rc;
			}
			/* Send order is increasing except for repairs. A jump in
			 * ack.first is reused audio, not a new DATA transmission. */
			if (off >= high) {
				new_bytes += n;
			}
			c->stats.sent++;
			c->stats.last_data_us = cup_now_us();
			high = high > off + n ? high : off + n;
			pace(c->interval_us);
		}
		rc = ask(c, POLL, 0, &ack);
		if (rc) {
			return rc;
		}
		if (ack.first < start || (ack.mask & 1)) {
			return -EPROTO;
		}
		stalls = ack.first == start ? stalls + 1 : 0;
		if (stalls >= 8) {
			return -ETIMEDOUT;
		}
		if (stalls) {
			pace(lesser(100000, c->stats.rtt_us + (1000U << stalls)));
		}
		if (ack.first < high || gap) {
			back_off(c);
		} else if (c->window < c->limit) {
			c->window++;
		}
		if (src->progress) {
			src->progress(src->ctx, ack.first);
		}
	}
	rc = ask(c, COMMIT, 0, &ack);
	if (rc || !ack.stored) {
		return rc ? rc : -EPROTO;
	}
	if (index && index != CUP_MARKS) {
		if (new_bytes > src->size - resumed) {
			return -EPROTO;
		}
		c->stats.resumed += src->size - resumed - new_bytes;
		c->stats.new_bytes += new_bytes;
	}
	c->stats.committed_us = cup_now_us();
	return 0;
}

int cup_upload(struct cup_client *c, const char session[14], uint16_t index,
	       const struct cup_source *src)
{
	return file_request(c, session, index, src, false);
}

int cup_verify_stored(struct cup_client *c, const char session[14], uint16_t index,
		      const struct cup_source *src)
{
	return file_request(c, session, index, src, true);
}

int cup_finish(struct cup_client *c, const char session[14], uint16_t count, bool marks)
{
	struct ack ack;

	prepare(c, session, 0, 0);
	put16(c->packet + CUP_HEADER, count);
	c->packet[CUP_HEADER + 2] = marks ? 1 : 0;
	int rc = ask(c, FINISH, 3, &ack);

	return rc ? rc : (ack.stored ? 0 : -EPROTO);
}
