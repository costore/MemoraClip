/*
 * Copyright (c) 2025 Seeed Technology Co., Ltd.
 *
 * SPDX-License-Identifier: Apache-2.0
 */

#ifndef CLIP_TRANSPORT_BLE_H
#define CLIP_TRANSPORT_BLE_H

#include <zephyr/kernel.h>
#include <stdint.h>
#include "transport.h"

/**
 * @brief Initialize BLE transport
 *
 * @return 0 on success, negative error code on failure
 */
int transport_ble_init(void);

/**
 * @brief Register BLE command callback
 *
 * When data is received from BLE, this callback will be invoked.
 *
 * @param callback Callback function
 * @return 0 on success, negative error code on failure
 */
int transport_ble_register_callback(transport_event_cb_t callback);

/**
 * @brief Update BLE connection status
 *
 * Called by BLE module when connection state changes.
 *
 * @param conn Connection pointer (NULL if disconnected)
 * @param ready True if ready for data transfer
 */
void transport_ble_update_connection(void *conn, bool ready);

/**
 * @brief Get BLE transport structure
 *
 * @return Pointer to BLE transport structure
 */
struct transport *transport_ble_get(void);

#endif /* CLIP_TRANSPORT_BLE_H */
