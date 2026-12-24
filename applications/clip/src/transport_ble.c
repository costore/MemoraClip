/*
 * Copyright (c) 2025 Seeed Technology Co., Ltd.
 *
 * SPDX-License-Identifier: Apache-2.0
 *
 * BLE is a control channel only. SMP is a separate GATT service.
 */
#include <zephyr/logging/log.h>
#include "transport_ble.h"
#include "ble.h"

LOG_MODULE_REGISTER(transport_ble, LOG_LEVEL_WRN);

/* BLE Transport Context */
static struct {
    struct transport tp;
    transport_event_cb_t event_cb;
    void *user_data;
} ble_ctx = {
    .tp = {
        .type = TRANSPORT_TYPE_BLE,
        .ready = false,
        .conn = NULL,
        .ops = NULL,
    },
};

/* BLE Transport Operations */
static int ble_transport_send(const uint8_t *data, uint16_t len)
{
    return ble_send(data, len);
}

static bool ble_transport_is_connected(void)
{
    return ble_is_connected() && ble_is_notify_enabled();
}

static void *ble_transport_get_conn(void)
{
    return ble_get_connection();
}

static const struct transport_ops ble_transport_ops = {
    .send = ble_transport_send,
    .is_connected = ble_transport_is_connected,
    .get_conn = ble_transport_get_conn,
};

/* BLE command callback wrapper */
static int ble_cmd_callback(const uint8_t *data, uint16_t len)
{
    LOG_DBG("BLE received: %u bytes", len);

    /* Notify transport layer */
    if (ble_ctx.event_cb) {
        ble_ctx.event_cb(TRANSPORT_TYPE_BLE, TRANSPORT_EVT_DATA_RECEIVED,
                        data, len, ble_ctx.user_data);
    }

    return 0;
}

/* Initialize BLE transport */
int transport_ble_init(void)
{
    ble_ctx.tp.ops = &ble_transport_ops;
    ble_ctx.tp.ready = false;
    ble_ctx.tp.conn = NULL;

    return 0;
}

/* Register BLE event callback */
int transport_ble_register_callback(transport_event_cb_t callback)
{
    ble_ctx.tp.event_cb = callback;
    ble_ctx.tp.user_data = &ble_ctx.tp;
    ble_ctx.event_cb = callback;
    ble_ctx.user_data = &ble_ctx.tp;

    /* Register BLE command callback */
    return ble_register_cmd_callback(ble_cmd_callback);
}

/* Update BLE connection status */
void transport_ble_update_connection(void *conn, bool ready)
{
    bool was_ready = ble_ctx.tp.ready;

    ble_ctx.tp.conn = conn;
    ble_ctx.tp.ready = ready;

    if (ready && !was_ready) {
        LOG_INF("BLE transport ready");
        if (ble_ctx.event_cb) {
            ble_ctx.event_cb(TRANSPORT_TYPE_BLE, TRANSPORT_EVT_READY,
                           NULL, 0, ble_ctx.user_data);
        }
    } else if (!ready && was_ready) {
        LOG_INF("BLE transport not ready");
        if (ble_ctx.event_cb) {
            ble_ctx.event_cb(TRANSPORT_TYPE_BLE, TRANSPORT_EVT_NOT_READY,
                           NULL, 0, ble_ctx.user_data);
        }
    }
}

/* Get BLE transport structure */
struct transport *transport_ble_get(void)
{
    return &ble_ctx.tp;
}
