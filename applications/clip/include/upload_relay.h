/* SPDX-License-Identifier: Apache-2.0 */
#ifndef CLIP_UPLOAD_RELAY_H
#define CLIP_UPLOAD_RELAY_H
#include <stdbool.h>
#include <stddef.h>
#include <stdint.h>

/* A relay is a leased UDP path for one bonded BLE link. The phone never
 * terminates DTLS and is never given the upload secret or a file command. */
int upload_relay_input(const uint8_t *p, size_t n, uint32_t epoch);
/* Includes dormant phones. A channel still requires a matching fresh offer. */
bool upload_relay_offered(void);
bool upload_relay_matches(const uint8_t *grant, bool link_check);
/* A dormant offer on this BLE connection permits a wake notification,
 * never opening the channel without a fresh response. */
bool upload_relay_can_request(const uint8_t *grant);
bool upload_relay_refresh(const uint8_t *grant, bool (*cancelled)(void));
bool upload_relay_open(const uint8_t *grant, bool link_check);
bool upload_relay_connected(void);
int upload_relay_send(const uint8_t *data, size_t n, bool (*cancelled)(void));
int upload_relay_receive(uint8_t *data, size_t n, uint32_t ms, bool (*cancelled)(void));
void upload_relay_close(void);

uint16_t ble_relay_mtu(void);
int ble_relay_notify(const uint8_t *packet, size_t n, uint32_t epoch);
#endif
