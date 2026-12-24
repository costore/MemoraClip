/* SPDX-License-Identifier: Apache-2.0 */
#include "live_audio.h"
#include <assert.h>
#include <pthread.h>
#include <sched.h>
#include <stdio.h>

static struct live_capture source;
static atomic_t done;
static unsigned last_frame, received;
int64_t k_uptime_get(void) { return 7; }

static bool push(uint32_t frame)
{
	uint8_t packet[80] = {0xb8};

	memcpy(packet + 1, &frame, sizeof(frame));
	return live_capture_push(&source, packet, sizeof(packet));
}

static void verify(struct live_burst *b)
{
	assert(b && b->count && b->count <= 25 && b->first > last_frame);
	for (uint16_t i = 0; i < b->count; i++) {
		uint32_t n;
		uint8_t *p = b->bytes + i * CUP_LIVE_FRAME;

		assert(p[0] == 80 && !p[1] && p[2] == 0xb8);
		memcpy(&n, p + 3, sizeof(n));
		assert(n == b->first + i);
		last_frame = n;
		received++;
	}
	live_burst_release(b);
}

static void *consumer(void *unused)
{
	(void)unused;
	for (;;) {
		struct live_burst *b = live_capture_take(&source);

		if (b) {
			sched_yield();
			verify(b);
		} else if (atomic_get(&done)) {
			break;
		} else {
			sched_yield();
		}
	}
	return NULL;
}

static void check_cadence(void)
{
	/* Three full half-seconds, then a stop at every possible frame offset. */
	for (unsigned tail = 0; tail < 25; ++tail) {
		struct live_capture c = {0};
		uint8_t packet[80] = {0x98};
		for (unsigned i = 1; i <= 75 + tail; ++i) {
			bool ready = live_capture_push(&c, packet, sizeof(packet));
			assert(ready == (i % 25 == 0));
			struct live_burst *b = live_capture_take(&c);
			if (ready) {
				assert(b && b->first == i - 24 && b->count == 25);
				live_burst_release(b);
			} else {
				assert(!b);
			}
		}
		assert(live_capture_flush(&c) == (tail != 0));
		if (tail) {
			struct live_burst *b = live_capture_take(&c);
			assert(b && b->first == 76 && b->count == tail);
			live_burst_release(b);
		}
		assert(!live_capture_flush(&c) && !live_capture_take(&c));
	}
}

int main(void)
{
	check_cadence();
	for (int i = 1; i < 25; i++) {
		assert(!push(i));
	}
	assert(!live_capture_take(&source));
	assert(push(25));
	struct live_burst *hold = live_capture_take(&source);
	assert(hold && hold->count == 25);
	for (int i = 26; i <= 350; i++) {
		push(i);
	}
	verify(hold);
	verify(live_capture_take(&source));
	assert(last_frame == 50);
	for (int i = 351; i <= 560; i++) {
		push(i);
	}
	verify(live_capture_take(&source));
	assert(last_frame == 550);
	assert(live_capture_flush(&source));
	verify(live_capture_take(&source));
	assert(last_frame == 560 && received == 3 * 25 + 10);
	unsigned before_stress = received;
	assert(!live_capture_push(&source, (const uint8_t *)"\0", 1));
	pthread_t worker;
	assert(!pthread_create(&worker, NULL, consumer, NULL));
	for (int i = 562; i <= 1000000; i++) {
		push(i);
		if (!(i % 100)) {
			sched_yield();
		}
	}
	live_capture_flush(&source);
	atomic_set(&done, 1);
	assert(!pthread_join(worker, NULL));
	struct live_burst *tail = live_capture_take(&source);
	if (tail) {
		verify(tail);
	}
	assert(received > before_stress && source.captured == 1000000);
	uint8_t zero[sizeof(source.slots[0].bytes)] = {0};
	for (int j = 0; j < 2; j++) {
		assert(!source.slots[j].busy);
		assert(!memcmp(source.slots[j].bytes, zero, sizeof(zero)));
	}
	printf("PASS live capture, 1000000 input frames, ordered, no overwrite, no backlog, %zu bytes\n",
	       sizeof(source));
	return 0;
}
