/* SPDX-License-Identifier: Apache-2.0 */
#pragma once
#include <stdint.h>
static inline uint16_t sys_get_be16(const uint8_t *b)
{
	return (uint16_t)b[0] << 8 | b[1];
}

static inline uint32_t sys_get_be32(const uint8_t *b)
{
	return (uint32_t)sys_get_be16(b) << 16 | sys_get_be16(b + 2);
}

static inline void sys_put_be32(uint32_t n, uint8_t *b)
{
	for (int i = 3; i >= 0; --i) {
		b[i] = n;
		n >>= 8;
	}
}
