/* SPDX-License-Identifier: Apache-2.0 */
/* Single-threaded Zephyr scheduler shim. Fail on a recursive or unbalanced lock. */
#pragma once
#include <assert.h>
#include <stdbool.h>
#include <stddef.h>
#include <stdint.h>

struct k_mutex { bool held; };
#define K_MUTEX_DEFINE(name) struct k_mutex name
#define k_mutex_lock(m, timeout) do { assert(!(m)->held); (m)->held = true; } while (0)
#define k_mutex_unlock(m) do { assert((m)->held); (m)->held = false; } while (0)
#define IS_ENABLED(x) (x)
#ifndef CONFIG_CLIP_REQUIRE_HUK
#define CONFIG_CLIP_REQUIRE_HUK 0
#endif

#define ARRAY_SIZE(v) (sizeof(v) / sizeof((v)[0]))
#define K_FOREVER (-1)
#define K_SECONDS(n) (1000 * (n))
#define K_MSEC(n) (n)
#define K_SEM_DEFINE(name, initial, limit) struct k_sem name = {initial}
#define K_THREAD_DEFINE(name, size, fn, ...) void run_##name(void) { fn(NULL, NULL, NULL); }
#define K_WORK_DELAYABLE_DEFINE(name, cb) struct k_work_delayable name = {.fn = cb}
#define atomic_get(x) __atomic_load_n(x, __ATOMIC_SEQ_CST)
#define atomic_set(x, v) __atomic_exchange_n(x, v, __ATOMIC_SEQ_CST)
#define atomic_inc(x) __atomic_fetch_add(x, 1, __ATOMIC_SEQ_CST)
#define atomic_cas(x, old, val) __sync_bool_compare_and_swap(x, old, val)
#define atomic_clear(x) atomic_set(x, 0)
#define MIN(x, y) ((x) < (y) ? (x) : (y))
#define MAX(x, y) ((x) > (y) ? (x) : (y))

typedef int atomic_t;
typedef int k_timeout_t;
struct k_work { int unused; };
struct k_work_delayable { void (*fn)(struct k_work *); unsigned due; };
struct k_sem { int count; };
static inline void k_work_init_delayable(struct k_work_delayable *w, void (*fn)(struct k_work *))
{
	w->fn = fn;
}

void k_work_reschedule(struct k_work_delayable *w, unsigned delay);
static inline void k_work_schedule(struct k_work_delayable *w, unsigned delay)
{
	if (!w->due) {
		k_work_reschedule(w, delay);
	}
}
void k_work_cancel_delayable(struct k_work_delayable *w);
int64_t k_uptime_get(void);
#define k_uptime_get_32() (uint32_t)k_uptime_get()
void k_sleep(int ms);
void k_sem_take(struct k_sem *s, int timeout);
void k_sem_give(struct k_sem *s);
#define k_current_get() NULL
static inline int k_thread_stack_space_get(void *self, size_t *out)
{
	(void)self;
	*out = 0;
	return 0;
}
size_t bin2hex(const uint8_t *src, size_t size, char *out, size_t len);
