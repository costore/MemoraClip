/* SPDX-License-Identifier: Apache-2.0 */
#ifndef CLIP_UPLOAD_PROTOCOL_H
#define CLIP_UPLOAD_PROTOCOL_H

#include "upload_dtls.h"

#define CUP_HEADER 32U
#define CUP_MAX_DATA (UPLOAD_MAX_PACKET - CUP_HEADER)
#define CUP_MARKS UINT16_MAX
#define CUP_MAX_WINDOW 32U
#define CUP_LIVE_FRAME 82U /* storage format: LE16 length + 80 Opus bytes */
#define CUP_LIVE_FRAMES 50U
#define CUP_LIVE_PACKET 13U

struct cup_source {
	/* Return zero only after filling exactly len bytes from the immutable file. */
	int (*read_at)(void *ctx, uint32_t offset, uint8_t *dst, size_t len);
	void (*progress)(void *ctx, uint32_t unique); /* advisory within this run */
	void *ctx;
	uint32_t size;
};

struct cup_stats {
	uint64_t read_us, hash_us, send_us, wait_us, read_bytes;
	uint64_t first_data_us, last_data_us, committed_us;
	uint32_t sent, retransmits, polls, timeouts, backpressure, rtt_us;
	uint32_t resumed, new_bytes;
};

struct cup_client {
	struct upload_dtls *link;
	struct cup_stats stats;
	uint8_t packet[UPLOAD_MAX_PACKET];
	uint32_t request, rto_ms, interval_us;
	uint16_t payload;
	uint8_t limit, window;
};

uint64_t cup_now_us(void);
int cup_hello(struct cup_client *c, struct upload_dtls *link,
	      const uint8_t device[8], const uint8_t scope[16],
	      uint16_t payload, uint8_t window, uint32_t interval_us,
	      uint32_t *server_time);
int cup_upload(struct cup_client *c, const char session[14], uint16_t index,
	       const struct cup_source *source);
/* Check an already stored file without sending audio, even on receipt loss. */
int cup_verify_stored(struct cup_client *c, const char session[14], uint16_t index,
		      const struct cup_source *source);
int cup_finish(struct cup_client *c, const char session[14], uint16_t count, bool marks);
int cup_live_open(struct cup_client *c, const char session[14]);
int cup_live_send(struct cup_client *c, const char session[14], uint32_t first,
		  const uint8_t *frames, uint16_t count, uint16_t *confirmed);
int cup_live_close(struct cup_client *c, const char session[14]);
#endif
