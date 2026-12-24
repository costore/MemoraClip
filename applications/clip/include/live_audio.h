/* SPDX-License-Identifier: Apache-2.0 */
#ifndef CLIP_LIVE_AUDIO_H
#define CLIP_LIVE_AUDIO_H
#include "audio.h"
#include "upload_protocol.h"
#include <zephyr/kernel.h>
#include <string.h>

/* Wi-Fi and the phone relay share this capture cadence. LIVE_OPEN still
 * advertises the protocol maximum of 50 frames, including on shorter bursts. */
#define LIVE_BATCH_MS 500U
#define LIVE_BATCH_FRAMES (LIVE_BATCH_MS / AUDIO_FRAME_MS)
_Static_assert(LIVE_BATCH_MS % AUDIO_FRAME_MS == 0 && LIVE_BATCH_FRAMES > 0 &&
	       LIVE_BATCH_FRAMES <= CUP_LIVE_FRAMES, "invalid live capture interval");

/* One producer (audio thread), one consumer (existing upload thread).
 * 'busy' protects a slot from its first write through the last retransmit.
 * The mailbox owns the newest complete burst until the worker claims it.
 * There is NO allocation, SD read, mutex or socket call in live_capture_push. */
struct live_burst {
	atomic_t busy;
	uint32_t first, ready_ms;
	uint16_t count;
	uint8_t bytes[LIVE_BATCH_FRAMES * CUP_LIVE_FRAME];
};

struct live_capture {
	struct live_burst slots[2];
	struct live_burst *writer; /* producer only */
	atomic_t latest, captured;
};

static inline void live_burst_release(struct live_burst *b)
{
	if (b) {
		/* Clear audio before making the slot available for reuse. */
		memset(b->bytes, 0, sizeof(b->bytes));
		atomic_clear(&b->busy);
	}
}

static inline struct live_burst *live_capture_take(struct live_capture *c)
{
	int old = atomic_clear(&c->latest);

	return old ? &c->slots[old - 1] : NULL;
}

static inline bool live_capture_flush(struct live_capture *c)
{
	struct live_burst *b = c->writer;

	if (!b) {
		return false;
	}
	c->writer = NULL;
	b->ready_ms = k_uptime_get_32();
	int old = atomic_set(&c->latest, (int)(b - c->slots) + 1);

	if (old) {
		live_burst_release(&c->slots[old - 1]);
	}
	return true;
}

static inline bool live_capture_push(struct live_capture *c, const uint8_t *opus, size_t n)
{
	uint32_t frame = (uint32_t)atomic_inc(&c->captured) + 1U;

	if (n != CUP_LIVE_FRAME - 2 || (opus[0] != 0x98 && opus[0] != 0xb8)) {
		/* Never send malformed bytes or renumber past a gap. */
		return live_capture_flush(c);
	}
	if (!c->writer) {
		for (size_t i = 0; i < ARRAY_SIZE(c->slots); i++) {
			if (atomic_cas(&c->slots[i].busy, 0, 1)) {
				c->writer = &c->slots[i];
				c->writer->first = frame;
				c->writer->count = 0;
				break;
			}
		}
		if (!c->writer) {
			return false;
		}
	}
	struct live_burst *b = c->writer;
	uint8_t *dst = b->bytes + b->count * CUP_LIVE_FRAME;

	dst[0] = (uint8_t)n;
	dst[1] = 0;
	memcpy(dst + 2, opus, n);
	return ++b->count == LIVE_BATCH_FRAMES && live_capture_flush(c);
}
#endif
