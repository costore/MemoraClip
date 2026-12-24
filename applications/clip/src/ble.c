/*
 * Copyright (c) 2025 Seeed Technology Co., Ltd.
 *
 * SPDX-License-Identifier: Apache-2.0
 */

#include <zephyr/kernel.h>
#include <zephyr/logging/log.h>
#include <zephyr/sys/reboot.h>
#include <string.h>
#include <stdio.h>
#include <zephyr/settings/settings.h>
#include <hal/nrf_ficr.h>

#include "ble.h"
#include "clip.h"
#include "at_server.h"
#include "transport.h"
#include "transport_ble.h"
#include "transfer.h"
#include "upload_relay.h"
#include "display.h"
#include "config.h"
#include "clip_event.h"

LOG_MODULE_REGISTER(ble, LOG_LEVEL_WRN); /* flash budget: INF kept for battery/wifi/storage/button/audio/main */

/* BLE context */
static struct ble_context ble_ctx = {
    .conn = NULL,
    .notify_enabled = false,
    .device_name = "Clip",
};

/* Command callback */
static ble_cmd_callback_t cmd_callback = NULL;

/* Response buffer */
static char response_buffer[BLE_RESPONSE_BUFFER_SIZE];

/* Service UUID: 6E400001-B5A3-F393-E0A9-E50E24DCCA9E */
static const struct bt_uuid_128 svc_uuid = BT_UUID_INIT_128(
    BT_UUID_128_ENCODE(0x6E400001, 0xB5A3, 0xF393, 0xE0A9, 0xE50E24DCCA9E));

/* Characteristic UUIDs */
static const struct bt_uuid_128 cmd_recv_uuid = BT_UUID_INIT_128(
    BT_UUID_128_ENCODE(0x6E400002, 0xB5A3, 0xF393, 0xE0A9, 0xE50E24DCCA9E));

static const struct bt_uuid_128 resp_send_uuid = BT_UUID_INIT_128(
    BT_UUID_128_ENCODE(0x6E400003, 0xB5A3, 0xF393, 0xE0A9, 0xE50E24DCCA9E));

/* Advertising data - dynamically built */
static struct bt_data ad[2];
static struct bt_data sd[1];
static uint8_t adv_flags = BT_LE_AD_GENERAL | BT_LE_AD_NO_BREDR;
static struct k_spinlock connection_lock;

static struct bt_conn *current_conn_ref(void)
{
    k_spinlock_key_t key = k_spin_lock(&connection_lock);
    struct bt_conn *conn = ble_ctx.conn ? bt_conn_ref(ble_ctx.conn) : NULL;

    k_spin_unlock(&connection_lock, key);
    return conn;
}

/* Only the first pairing initializes the shared legacy Wi-Fi password. */
static bool first_pairing;

/* Work queue for advertising restart */
/* Advertising must be on whenever no peer is connected. Zephyr does not
 * restart legacy advertising after a connection attempt that failed to be
 * established (HCI 0x3e), and a start that fails is not retried anywhere
 * else. Both were seen on the bench after a WiFi bring-up had dropped the
 * BLE link: the device stayed invisible until its button was pressed. So
 * this looks again every ADV_ENSURE_PERIOD while nobody is connected; with
 * advertising already on it costs no HCI command (bt_le_adv_start() then
 * answers -EALREADY in the host). */
#define ADV_ENSURE_PERIOD K_SECONDS(5)

static void adv_work_handler(struct k_work *work);
static K_WORK_DELAYABLE_DEFINE(adv_work, adv_work_handler);

/* Track current advertising speed */
static bool is_fast_adv;
static bool advertising_ready;

/* Fast advertising: for initial pairing discovery (100-150ms) */
static const struct bt_le_adv_param adv_param_fast =
    BT_LE_ADV_PARAM_INIT(BT_LE_ADV_OPT_CONN, BT_GAP_ADV_FAST_INT_MIN_1,
                         BT_GAP_ADV_FAST_INT_MAX_1, NULL);

/* "Slow" advertising: ~100-150ms — a middle ground. Connection-friendly
 * (a scanning phone connects within ~1 adv interval) but ~2x slower than
 * the 30-60ms fast bug. 1-2s was too slow to connect reliably. */
static const struct bt_le_adv_param adv_param_slow =
    BT_LE_ADV_PARAM_INIT(BT_LE_ADV_OPT_CONN,
                         BT_GAP_ADV_FAST_INT_MIN_2,
                         BT_GAP_ADV_FAST_INT_MAX_2, NULL);

#define ADV_FAST_TIMEOUT_MS  CONFIG_CLIP_ADV_FAST_TIMEOUT_MS   /* Switch to slow advertising after N ms */
#define BLE_INACTIVITY_TIMEOUT_MS (5 * 60 * 1000)  /* 5 minutes */

static struct k_work_delayable adv_timeout_work;
static struct k_work_delayable inactivity_work;

/* Work for security timeout */
static struct k_work_delayable security_timeout_work;

/* Work for requesting security */
static struct k_work_delayable security_request_work;

static void security_request_handler(struct k_work *work)
{
    struct bt_conn *conn = current_conn_ref();

    if (!conn) {
        return;
    }
    bool known = bt_le_bond_exists(BT_ID_DEFAULT, bt_conn_get_dst(conn));

    /* A remote pairing request may already have displayed a passkey.
     * Do not shorten its deadline to the silent reconnect timeout. */
    if (!ble_control_epoch()) {
        k_work_schedule(&security_timeout_work, known ? K_SECONDS(10) : K_SECONDS(60));
        int err = bt_conn_set_security(conn, known ? BT_SECURITY_L2 : BT_SECURITY_L4);

        if (err && err != -EALREADY) {
            LOG_WRN("Security request failed: %d", err);
            /* Never evict a stored owner on re-encryption failure. */
            (void)bt_conn_disconnect(conn, BT_HCI_ERR_AUTH_FAIL);
        }
    }
    bt_conn_unref(conn);
}

/* MTU exchange */
static volatile bool mtu_exchanged;
static struct k_work_delayable mtu_work;

/* MTU exchange callback */
static void mtu_exchange_cb(struct bt_conn *conn, uint8_t err,
                            struct bt_gatt_exchange_params *params)
{
    if (!err) {
        mtu_exchanged = true;
        LOG_DBG("MTU: %u", bt_gatt_get_mtu(conn));
    } else {
        LOG_WRN("MTU fail: %d", err);
        mtu_exchanged = true;
    }
}

/* MTU exchange params */
static struct bt_gatt_exchange_params mtu_params = {
    .func = mtu_exchange_cb,
};

/* Request MTU exchange. The host stack only invokes the completion
 * callback when this device sends the MTU request itself. If the central
 * already exchanged the MTU, bt_gatt_exchange_mtu() returns -EALREADY
 * without calling the callback, so mark the exchange as done here.
 * Otherwise mtu_exchanged would stay false forever and a later connection
 * parameter update would re-trigger the connect-time default parameter
 * request. */
static void ble_mtu_exchange_try(struct bt_conn *conn)
{
    int err = bt_gatt_exchange_mtu(conn, &mtu_params);

    if (err == -EALREADY) {
        mtu_exchanged = true;
    }
}

/* Delayed MTU exchange handler */
static void mtu_work_handler(struct k_work *work)
{
    struct bt_conn *conn = current_conn_ref();

    if (conn) {
        ble_mtu_exchange_try(conn);
        bt_conn_unref(conn);
    }
}

/* Coexistence-friendly defaults: moderate interval + long supervision
 * timeout so a WiFi-AP cold start doesn't supervise the BLE link out.
 * History: interval=6/timeout=500 (5 s) disconnected on WiFi-on; 8 s
 * survived a normal AP start but not the RPU cold-boot path now used to
 * recover a wedged RPU (down + 2 s settle + up + ready wait can exceed
 * 10 s of effectively unavailable airtime). 16 s covers that with margin
 * while still dropping a genuinely dead link in reasonable time. */
static const struct bt_le_conn_param conn_params_default = {
    .interval_min = 15,   /* 18.75 ms */
    .interval_max = 30,   /* 37.5 ms */
    .latency = 0,
    .timeout = 1600,      /* 16 s */
};

static volatile uint16_t conn_interval_units;

/* Relaxed params for as long as a Wi-Fi session is up: the nRF70 RPU holds
 * the radio for seconds at a time while it is brought up or cold-booted,
 * so BLE demands as little airtime as possible. The long interval also
 * means fewer anchor points that could be missed while the coexistence
 * arbiter favours WiFi. */
static const struct bt_le_conn_param conn_params_wifi_busy = {
    .interval_min = 60,   /* 75 ms */
    .interval_max = 90,   /* 112.5 ms */
    .latency = 0,
    .timeout = 1600,      /* 16 s */
};

/* True while a Wi-Fi session wants the relaxed parameters. */
static bool wifi_busy_params;

/* Given whenever the link has applied a connection parameter update. */
static K_SEM_DEFINE(param_updated_sem, 0, 1);

/* LE parameters updated callback */
static void le_param_updated(struct bt_conn *conn, uint16_t interval,
                             uint16_t latency, uint16_t timeout)
{

    conn_interval_units = interval;
    k_sem_give(&param_updated_sem);

    if (!mtu_exchanged && ble_ctx.conn == conn) {
        ble_mtu_exchange_try(conn);
        /* After MTU exchange, request the parameters of the moment: the
         * fast default ones, or the relaxed Wi-Fi ones for a peer that
         * connects while a Wi-Fi session is up. */
        bt_conn_le_param_update(conn,
                wifi_busy_params ? &conn_params_wifi_busy : &conn_params_default);
    }
}

uint16_t ble_get_conn_interval(void)
{
    return conn_interval_units;
}

/* True once the link runs on the relaxed timing. */
static bool wifi_params_relaxed(void)
{
    return conn_interval_units >= conn_params_wifi_busy.interval_min &&
           conn_interval_units <= conn_params_wifi_busy.interval_max;
}

/* How long wifi_on() waits for the link to have changed its timing before
 * it touches the RPU. On a connection younger than
 * CONFIG_BT_CONN_PARAM_UPDATE_TIMEOUT (5 s) the host holds the request
 * until its own timer fires; the central then picks the instant (0.2-1.3 s
 * on the bench). */
#define WIFI_BUSY_PARAMS_WAIT K_SECONDS(7)

void ble_set_wifi_busy(bool busy)
{
    wifi_busy_params = busy;

    struct bt_conn *conn = current_conn_ref();
    if (!conn) {
        return;
    }

    k_sem_reset(&param_updated_sem);
    int err = bt_conn_le_param_update(conn,
                    busy ? &conn_params_wifi_busy : &conn_params_default);
    bt_conn_unref(conn);
    if (err) {
        if (err != -EALREADY) {
            LOG_DBG("wifi-busy param update (%d) failed: %d", busy, err);
            wifi_busy_params = false;
        }
        return;
    }
    if (!busy) {
        return;
    }

    if (wifi_params_relaxed()) {
        return;
    }

    /* Wait for the update before the RPU is powered. A change of timing
     * still in flight when the bring-up starts was lost on the bench, and
     * a link whose two sides disagree on the timing is dead: 4 of 14
     * AT+WIFI=on ended in a supervision timeout 16 s later, the reply to
     * the command included. The restore at wifi_off() needs no such care,
     * the radio is quiet there. */
    k_timepoint_t end = sys_timepoint_calc(WIFI_BUSY_PARAMS_WAIT);

    while (ble_ctx.conn) {
        k_timeout_t left = sys_timepoint_timeout(end);

        if (K_TIMEOUT_EQ(left, K_NO_WAIT) ||
            k_sem_take(&param_updated_sem, left) != 0) {
            LOG_WRN("wifi-busy conn params: no update in time");
            break;
        }
        if (wifi_params_relaxed()) {
            break;
        }
        /* An update that was not ours (the connect-time one on a young
         * link): ours is still to come. */
    }
}

/* Reject connection parameters that are too aggressive */
static bool le_param_req(struct bt_conn *conn, struct bt_le_conn_param *param)
{
    /* Require a coexistence-friendly minimum so WiFi AP bring-up (and the
     * RPU cold-boot recovery path, which can hold the radio for 10 s+)
     * can't supervise the link out. */
    if (param->timeout < 1600) {
        LOG_DBG("Clamping conn params: timeout %u", param->timeout);
        param->timeout = 1600;
        param->interval_min = 30;
        param->interval_max = 50;
        param->latency = 0;
        return true; /* accept the clamped counter-proposal (false = reject) */
    }

    LOG_DBG("accept: int=%u-%u lat=%u to=%u",
            param->interval_min, param->interval_max, param->latency, param->timeout);
    return true;
}

/* Security timeout handler */
static void security_timeout_handler(struct k_work *work)
{
    struct bt_conn *conn = current_conn_ref();

    if (conn) {
        /* An earlier timeout may already be queued when the prompt opens. */
        if (!ble_control_epoch() && !k_work_delayable_remaining_get(&security_timeout_work)) {
            LOG_WRN("Security timeout");
            (void)bt_conn_disconnect(conn, BT_HCI_ERR_AUTH_FAIL);
        }
        bt_conn_unref(conn);
    }
}

/* A separate binary characteristic keeps DTLS fragments out of the AT
 * parser, including when a button event interrupts a large datagram. */
static const struct bt_uuid_128 relay_uuid = BT_UUID_INIT_128(
    BT_UUID_128_ENCODE(0x6E40F004, 0xB5A3, 0xF393, 0xE0A9, 0xE50E24DCCA9E));

static ssize_t relay_recv_write(struct bt_conn *conn, const struct bt_gatt_attr *attr,
                                const void *buf, uint16_t len, uint16_t offset, uint8_t flags)
{
    uint32_t epoch = ble_control_epoch();
    if (!epoch || conn != ble_ctx.conn ||
        !bt_le_bond_exists(BT_ID_DEFAULT, bt_conn_get_dst(conn)) ||
        !bt_gatt_is_subscribed(conn, attr, BT_GATT_CCC_NOTIFY)) {
        return BT_GATT_ERR(BT_ATT_ERR_AUTHENTICATION);
    }
    if (offset || !len || len > 180) {
        return BT_GATT_ERR(BT_ATT_ERR_INVALID_PDU);
    }
    int rc = upload_relay_input(buf, len, epoch);
    if (rc < 0) {
        return BT_GATT_ERR(BT_ATT_ERR_INVALID_PDU);
    }
    if (rc > 0) {
        transfer_relay_available();
    }
    return len;
}

/* Forward declarations */
static ssize_t cmd_recv_write(struct bt_conn *conn,
                              const struct bt_gatt_attr *attr,
                              const void *buf, uint16_t len,
                              uint16_t offset, uint8_t flags);
static void resp_ccc_cfg_changed(const struct bt_gatt_attr *attr, uint16_t value);
BT_GATT_SERVICE_DEFINE(clip_svc,
    /* Primary Service */
    BT_GATT_PRIMARY_SERVICE(&svc_uuid.uuid),

    /* Command Receive Characteristic (Write) */
    BT_GATT_CHARACTERISTIC(&cmd_recv_uuid.uuid,
                           BT_GATT_CHRC_WRITE_WITHOUT_RESP,
                           BT_GATT_PERM_WRITE_ENCRYPT,
                           NULL, cmd_recv_write, NULL),

    /* Response Send Characteristic (Notify) */
    BT_GATT_CHARACTERISTIC(&resp_send_uuid.uuid,
                           BT_GATT_CHRC_NOTIFY,
                           BT_GATT_PERM_READ,
                           NULL, NULL, NULL),
    BT_GATT_CCC(resp_ccc_cfg_changed,
                BT_GATT_PERM_READ | BT_GATT_PERM_WRITE_ENCRYPT),
    BT_GATT_CHARACTERISTIC(&relay_uuid.uuid,
                           BT_GATT_CHRC_NOTIFY | BT_GATT_CHRC_WRITE_WITHOUT_RESP,
                           BT_GATT_PERM_WRITE_ENCRYPT,
                           NULL, relay_recv_write, NULL),
    BT_GATT_CCC(NULL, BT_GATT_PERM_READ | BT_GATT_PERM_WRITE_ENCRYPT),
);

uint16_t ble_relay_mtu(void)
{
    struct bt_conn *conn = current_conn_ref();
    if (!conn) {
        return 0;
    }
    uint16_t mtu = bt_gatt_get_mtu(conn);
    bt_conn_unref(conn);
    return mtu;
}

int ble_relay_notify(const uint8_t *packet, size_t n, uint32_t epoch)
{
    struct bt_conn *conn = current_conn_ref();
    if (!conn) {
        return -ENOTCONN;
    }
    int rc = -ENOTCONN;
    const struct bt_gatt_attr *value = &clip_svc.attrs[7];
    if (epoch && epoch == ble_control_epoch() && bt_gatt_is_subscribed(conn, value, BT_GATT_CCC_NOTIFY)) {
        rc = bt_gatt_notify(conn, value, packet, n);
        if (!rc && (n < 8 || (!packet[4] && !packet[5]))) {
            ble_activity_refresh();
        }
    }
    bt_conn_unref(conn);
    return rc;
}

/* CCC callback */
static void resp_ccc_cfg_changed(const struct bt_gatt_attr *attr, uint16_t value)
{
    ble_ctx.notify_enabled = (value & BT_GATT_CCC_NOTIFY);
    LOG_DBG("Notify: %d", ble_ctx.notify_enabled);

    /* Update transport when connection and notification are both ready */
    if (ble_ctx.notify_enabled && ble_ctx.conn) {
        transport_ble_update_connection(ble_ctx.conn, true);
        LOG_DBG("BLE: conn+notify ready");
    } else if (!ble_ctx.notify_enabled && ble_ctx.conn) {
        /* Notification disabled - clear transport */
        transport_ble_update_connection(ble_ctx.conn, false);
        LOG_DBG("BLE transport: notification disabled");
    }
    /* Note: if CCC is written before connection, transport will be set in connected() callback */
}

static void generate_device_name(void)
{
    uint32_t device_id_low = nrf_ficr_deviceid_get(NRF_FICR, 0);
    uint16_t id_suffix = device_id_low & 0xFFFF;
    snprintf(ble_ctx.device_name, sizeof(ble_ctx.device_name),
             "Clip %04X", id_suffix);
    LOG_DBG("Device name: %s", ble_ctx.device_name);
}

/* Advertising fast→slow timeout handler */
static void adv_timeout_handler(struct k_work *work)
{
	/* Skip if already connected (no advertising active) */
	if (ble_is_connected()) {
		return;
	}

	/* Drop to slow advertising when idle — applies to bonded AND unbonded.
	 * Slow adv is still discoverable/connitable (just ~1-2s to find vs
	 * instant); staying fast forever wastes too much idle current. */
	enum clip_state state = clip_event_get_state();
	if (state != CLIP_STATE_IDLE) {
		k_work_reschedule(&adv_timeout_work, K_MSEC(ADV_FAST_TIMEOUT_MS));
		return;
	}

	LOG_INF("slow adv");
	is_fast_adv = false;
	bt_le_adv_stop();
	int err = bt_le_adv_start(&adv_param_slow, ad, ARRAY_SIZE(ad),
				  sd, ARRAY_SIZE(sd));
	if (err && err != -EALREADY) {
		LOG_ERR("slow adv start failed: %d", err);
	}
}

/* BLE inactivity timeout handler - disconnect after 5 minutes idle */
static void inactivity_timeout_handler(struct k_work *work)
{
    struct bt_conn *conn = current_conn_ref();

    if (conn) {
        (void)bt_conn_disconnect(conn, BT_HCI_ERR_REMOTE_USER_TERM_CONN);
        bt_conn_unref(conn);
    }
}

/* Advertising (re)start: after a disconnect, and every ADV_ENSURE_PERIOD
 * while disconnected (see above). */
static void adv_work_handler(struct k_work *work)
{
	int err;
	const struct bt_le_adv_param *param = ble_is_bonded()
		? &adv_param_slow : &adv_param_fast;

	ARG_UNUSED(work);

	if (ble_ctx.conn) {
		return;
	}

	err = bt_le_adv_start(param, ad, ARRAY_SIZE(ad), sd, ARRAY_SIZE(sd));
	k_work_reschedule(&adv_work, ADV_ENSURE_PERIOD);
	if (err == -EALREADY) {
		/* On, as it should be. The fast-to-slow switch keeps its own
		 * timer: pushed back here, an unbonded device would never
		 * leave the fast interval. */
		return;
	}
	if (err) {
		LOG_ERR("adv restart failed: %d", err);
		return;
	}

	/* Started now, after a disconnect or a connection attempt that was
	 * never established: the fast-to-slow timer starts with it. */
	k_work_reschedule(&adv_timeout_work, K_MSEC(ADV_FAST_TIMEOUT_MS));
	is_fast_adv = true;
}

/* Bond count callback for checking existing bonds */
static void count_bond_cb(const struct bt_bond_info *info, void *user_data)
{
    unsigned int *count = user_data;
    (*count)++;
}

/* Each new connection gets a fresh identifier, also carried in the AT queue.
 * Do not carry an ownership confirmation across reconnects. */
static atomic_t next_epoch;
static atomic_t control_epoch;
static K_MUTEX_DEFINE(control_tx);

uint32_t ble_control_epoch(void)
{
    return atomic_get(&control_epoch);
}

/* Connection callbacks */
static void connected(struct bt_conn *conn, uint8_t err)
{
    char addr[BT_ADDR_LE_STR_LEN];

    if (err) {
        LOG_WRN("Connection failed: err=%u", err);
        return;
    }

    bt_addr_le_to_str(bt_conn_get_dst(conn), addr, sizeof(addr));
    k_spinlock_key_t key = k_spin_lock(&connection_lock);
    atomic_clear(&control_epoch);
    ble_ctx.conn = bt_conn_ref(conn);
    k_spin_unlock(&connection_lock, key);
    mtu_exchanged = false;

    /* Update transport layer with new connection */
    /* Check if CCC was already written (it might have been written before connection callback) */
    if (ble_ctx.notify_enabled) {
        /* CCC already enabled - set transport as ready */
        transport_ble_update_connection(conn, true);
    } else {
        /* CCC not yet written - set transport but not ready */
        transport_ble_update_connection(conn, false);
        LOG_DBG("BLE transport: waiting for CCC");
    }

    /* Check whether this is a known bonded device or a new one */
    first_pairing = !ble_is_bonded();

    if (bt_le_bond_exists(BT_ID_DEFAULT, bt_conn_get_dst(conn))) {
        LOG_INF("conn: %s (bonded)", addr);
        /* Already bonded: notify display immediately (no pairing_complete
         * callback will fire for re-encryption of an existing bond). */
        display_post_event(UI_EVENT_BONDED);
    } else {
        LOG_INF("conn: %s (new)", addr);
    }

    ble_notify_event("ble", "connected");

    /* Immediately require encryption. If no bond exists, this triggers
     * SMP pairing. If a bond exists, it triggers re-encryption with
     * the stored LTK. Devices that refuse will be disconnected in
     * security_changed().
     * Use work queue to avoid blocking in the connection callback.
     */
    k_work_schedule(&security_request_work, K_NO_WAIT);

    /* Delay MTU exchange until after security is established */
    k_work_schedule(&mtu_work, K_MSEC(1000));

    /* Start BLE inactivity timeout */
    k_work_reschedule(&inactivity_work,
		      K_MSEC(BLE_INACTIVITY_TIMEOUT_MS));
}

static void disconnected(struct bt_conn *conn, uint8_t reason)
{
    if (ble_ctx.conn == conn) {
        char addr[BT_ADDR_LE_STR_LEN];

        bt_addr_le_to_str(bt_conn_get_dst(conn), addr, sizeof(addr));
        k_spinlock_key_t key = k_spin_lock(&connection_lock);
        atomic_clear(&control_epoch);
        ble_ctx.conn = NULL;
        ble_ctx.notify_enabled = false;
        k_spin_unlock(&connection_lock, key);
        bt_conn_unref(conn);

        k_work_cancel_delayable(&mtu_work);
        k_work_cancel_delayable(&security_request_work);
        k_work_cancel_delayable(&security_timeout_work);
        k_work_cancel_delayable(&inactivity_work);
        k_work_cancel_delayable(&adv_timeout_work);

        LOG_INF("disc: %s r=0x%02x", addr, reason);

        /* Clear transport layer */
        transport_ble_update_connection(NULL, false);

        /* Notify display that BLE disconnected */
        display_post_event(UI_EVENT_BLE_DISCONNECTED);

        /* Cancel OTA if in progress */
        clip_event_ota_cancel();

        ble_notify_event("ble", "disconnected");

        /* Restart advertising via work queue */
        k_work_reschedule(&adv_work, K_NO_WAIT);
    }
}

/* Disconnect any connection that did not reach encryption level 2 */
static void security_changed(struct bt_conn *conn, bt_security_t level,
                             enum bt_security_err err)
{
    char addr[BT_ADDR_LE_STR_LEN];

    bt_addr_le_to_str(bt_conn_get_dst(conn), addr, sizeof(addr));

    /* Cancel security timeout */
    k_work_cancel_delayable(&security_timeout_work);

    LOG_INF("sec: %s lv=%d err=%d", addr, level, err);

    if (err == BT_SECURITY_ERR_PIN_OR_KEY_MISSING) {
        /* Remote has a stale bond key that we no longer have locally.
         * Do NOT call bt_unpair() here - local bond is already absent,
         * calling it would erase any *other* valid local bonds.
         * Just disconnect; the phone will re-pair on the next connection.
         */
        LOG_WRN("stale bond: %s", addr);
        bt_conn_disconnect(conn, BT_HCI_ERR_PIN_OR_KEY_MISSING);
        return;
    }

    if (err) {
        LOG_WRN("sec fail: %s lv=%d err=%d",
                addr, level, err);
        bt_conn_disconnect(conn, BT_HCI_ERR_AUTH_FAIL);
        return;
    }

    /* Re-encryption of an existing 1.0 bond can be unauthenticated.
     * New pairing requires authenticated LE Secure Connections. */
    if (level < BT_SECURITY_L2 || bt_conn_enc_key_size(conn) != 16 ||
        (level < BT_SECURITY_L4 &&
         !bt_le_bond_exists(BT_ID_DEFAULT, bt_conn_get_dst(conn)))) {
        LOG_WRN("sec low: %s lv=%d",
                addr, level);
        bt_conn_disconnect(conn, BT_HCI_ERR_AUTH_FAIL);
        return;
    }

    k_spinlock_key_t key = k_spin_lock(&connection_lock);
    if (conn == ble_ctx.conn && !ble_control_epoch()) {
        atomic_set(&control_epoch, (uint32_t)atomic_inc(&next_epoch) + 1U);
    }
    k_spin_unlock(&connection_lock, key);
    LOG_INF("sec ok: %s lv=%d", addr, level);
}

/* A phone can request a new passkey even if the Clip still has its bond.
 * Give the user the same input window as for a first pairing. */
static void show_passkey(struct bt_conn *conn, unsigned int passkey)
{
    struct bt_conn *active = current_conn_ref();

    if (!active) {
        return;
    }
    if (conn != active) {
        bt_conn_unref(active);
        return;
    }
    if (!ble_control_epoch()) {
        k_work_reschedule(&security_timeout_work, K_SECONDS(60));
    }
    bt_conn_unref(active);
    char digits[7];
    snprintk(digits, sizeof(digits), "%06u", passkey);
    display_post_notice("Pair Clip", digits);
}

static void pairing_cancel(struct bt_conn *conn)
{
    display_post_notice("Pair Clip", "Cancelled");
}

static struct bt_conn_auth_cb auth_callbacks = {
    .passkey_display = show_passkey,
    .cancel = pairing_cancel,
};

/* Pairing info callbacks */
static void pairing_complete(struct bt_conn *conn, bool bonded)
{
    char addr[BT_ADDR_LE_STR_LEN];

    bt_addr_le_to_str(bt_conn_get_dst(conn), addr, sizeof(addr));
    LOG_INF("paired: %s b=%d", addr, bonded);

    if (bonded) {
        LOG_INF("saving bond keys");
        int err = settings_save();
        if (err) {
            LOG_WRN("settings_save after pairing failed: %d", err);
        } else {
            LOG_INF("keys saved");
        }

        if (first_pairing) {
            first_pairing = false;
            config_generate_wifi_password();
        }

        display_post_event(UI_EVENT_BONDED);
    }
}

static void pairing_failed(struct bt_conn *conn, enum bt_security_err reason)
{
    char addr[BT_ADDR_LE_STR_LEN];

    bt_addr_le_to_str(bt_conn_get_dst(conn), addr, sizeof(addr));
    LOG_WRN("pair fail: %s r=%d", addr, reason);
    bt_conn_disconnect(conn, BT_HCI_ERR_AUTH_FAIL);
}

static struct bt_conn_auth_info_cb auth_info_callbacks = {
    .pairing_complete = pairing_complete,
    .pairing_failed = pairing_failed,
};

static struct bt_conn_cb conn_callbacks = {
    .connected = connected,
    .disconnected = disconnected,
    .le_param_updated = le_param_updated,
    .le_param_req = le_param_req,
    .security_changed = security_changed,
};

/* Write callback for command receive */
static ssize_t cmd_recv_write(struct bt_conn *conn,
                              const struct bt_gatt_attr *attr,
                              const void *buf, uint16_t len,
                              uint16_t offset, uint8_t flags)
{
    ARG_UNUSED(attr);
    ARG_UNUSED(flags);

    if (offset != 0) {
        return BT_GATT_ERR(BT_ATT_ERR_INVALID_OFFSET);
    }
    if (conn != ble_ctx.conn || !ble_control_epoch() ||
        !bt_le_bond_exists(BT_ID_DEFAULT, bt_conn_get_dst(conn))) {
        return BT_GATT_ERR(BT_ATT_ERR_AUTHENTICATION);
    }

    /* Validate length */
    if (len == 0 || len >= 256) {
        LOG_DBG("Invalid command length: %u", len);
        return BT_GATT_ERR(BT_ATT_ERR_INVALID_PDU);
    }

    /* Submit to AT server queue */
    int ret = at_server_submit_cmd(buf, len, TRANSPORT_TYPE_BLE);
    if (ret != 0) {
        LOG_WRN("AT server submit failed: %d", ret);
        return BT_GATT_ERR(BT_ATT_ERR_INSUFFICIENT_RESOURCES);
    }

    /* Refresh BLE inactivity timeout on activity */
    ble_activity_refresh();

    return len;
}

/* Public API implementation */
int ble_init(void)
{
    int err;

    /* Generate device name */
    generate_device_name();

    /* Set GAP device name (shown after connection) */
    err = bt_set_name(ble_ctx.device_name);
    if (err) {
        LOG_ERR("bt_set_device_name failed: %d", err);
        return err;
    }

    /* Build advertising data dynamically */
    adv_flags = BT_LE_AD_GENERAL | BT_LE_AD_NO_BREDR;
    ad[0].type = BT_DATA_FLAGS;
    ad[0].data_len = sizeof(adv_flags);
    ad[0].data = &adv_flags;

    ad[1].type = BT_DATA_NAME_COMPLETE;
    ad[1].data_len = strlen(ble_ctx.device_name);
    ad[1].data = (uint8_t *)ble_ctx.device_name;

    /* Build scan response data with service UUID */
    /* Scan responses carry the little-endian binary UUID. */
    sd[0].type = BT_DATA_UUID128_ALL;
    sd[0].data_len = sizeof(svc_uuid.val);
    sd[0].data = svc_uuid.val;

    /* Initialize work queues */
    k_work_init_delayable(&security_timeout_work, security_timeout_handler);
    k_work_init_delayable(&security_request_work, security_request_handler);
    k_work_init_delayable(&mtu_work, mtu_work_handler);
    k_work_init_delayable(&adv_timeout_work, adv_timeout_handler);
    k_work_init_delayable(&inactivity_work, inactivity_timeout_handler);

    /* Register connection callbacks */
    bt_conn_cb_register(&conn_callbacks);

    /* Register pairing/authentication callbacks */
    bt_conn_auth_cb_register(&auth_callbacks);
    bt_conn_auth_info_cb_register(&auth_info_callbacks);

    /* Enable Bluetooth */
    err = bt_enable(NULL);
    if (err) {
        LOG_ERR("bt_enable: %d", err);
        return err;
    }

    /* Load BT settings (bond keys). Guard with the watchdog: a corrupt
     * settings file (e.g. from repeated pair/unpair) blocks ~40s. */
    settings_load_watchdog_arm();
    settings_load_subtree("bt");
    settings_load_watchdog_disarm();

    /* If not bonded, switch display to pairing guide */
    if (!ble_is_bonded()) {
        display_post_event(UI_EVENT_PAIRING_SHOW);
    }

    return 0;
}

/* Only publish SMP after the admission callback and recording state are
 * initialized. A central may reconnect as soon as advertising resumes. */
void ble_start_advertising(void)
{
    advertising_ready = true;
    int err = bt_le_adv_start(&adv_param_fast, ad, ARRAY_SIZE(ad), sd, ARRAY_SIZE(sd));
    if (err) {
        if (err != -EALREADY) {
            LOG_ERR("adv start failed: %d", err);
        }
    }
    /* And keep it on while no peer is connected (ADV_ENSURE_PERIOD). */
    k_work_reschedule(&adv_work, ADV_ENSURE_PERIOD);

    /* Schedule switch to slow advertising (stays fast if unbonded) */
    k_work_schedule(&adv_timeout_work, K_MSEC(ADV_FAST_TIMEOUT_MS));
    is_fast_adv = true;
}

int ble_register_cmd_callback(ble_cmd_callback_t callback)
{
    if (callback) {
        cmd_callback = callback;
        return 0;
    }
    return -EINVAL;
}

/* A command reply and an asynchronous button event can both span ATT
 * notifications. Keep each JSON object contiguous and on its original
 * encrypted link, even if the central reconnects during a long scan. */
int ble_send_for_epoch(const uint8_t *data, uint16_t len, uint32_t epoch)
{
    int rc = -ENOTCONN;
    struct bt_conn *conn = NULL;

    if (!epoch || k_mutex_lock(&control_tx, K_SECONDS(2))) {
        return -ENOTCONN;
    }
    k_spinlock_key_t key = k_spin_lock(&connection_lock);
    if (ble_ctx.conn && ble_ctx.notify_enabled && ble_control_epoch() == epoch) {
        conn = bt_conn_ref(ble_ctx.conn);
    }
    k_spin_unlock(&connection_lock, key);
    if (conn) {
        uint16_t mtu = bt_gatt_get_mtu(conn);
        ble_activity_refresh();
        for (size_t offset = 0; offset < len && mtu > 3;) {
            if (ble_control_epoch() != epoch) {
                rc = -ENOTCONN;
                break;
            }
            size_t chunk = MIN(len - offset, (size_t)mtu - 3);
            rc = bt_gatt_notify(conn, &clip_svc.attrs[4], data + offset, chunk);
            if (rc) {
                break;
            }
            offset += chunk;
        }
        bt_conn_unref(conn);
    }
    k_mutex_unlock(&control_tx);
    return rc;
}

int ble_send(const uint8_t *data, uint16_t len)
{
    return ble_send_for_epoch(data, len, ble_control_epoch());
}

int ble_notify_state_change(const char *state, const char *session_id, int duration)
{
    char buf[128];
    int len;

    if (!ble_ctx.conn || !ble_ctx.notify_enabled) {
        return -ENOTCONN;
    }

    if (duration >= 0) {
        len = snprintf(buf, sizeof(buf),
                       "{\"event\":\"state\",\"state\":\"%s\","
                       "\"session\":\"%s\",\"duration\":%d}",
                       state, session_id, duration);
    } else {
        len = snprintf(buf, sizeof(buf),
                       "{\"event\":\"state\",\"state\":\"%s\","
                       "\"session\":\"%s\"}",
                       state, session_id);
    }

    return ble_send(buf, len);
}

int ble_notify_mark(const char *session_id, int mark_count)
{
    char buf[96];
    int len;

    if (!ble_ctx.conn || !ble_ctx.notify_enabled) {
        return -ENOTCONN;
    }

    len = snprintf(buf, sizeof(buf),
                   "{\"event\":\"mark\",\"session\":\"%s\","
                   "\"mark_count\":%d}",
                   session_id, mark_count);

    return ble_send(buf, len);
}

int ble_notify_event(const char *name, const char *status)
{
    char buf[96];
    int len;

    if (!ble_ctx.conn || !ble_ctx.notify_enabled) {
        return -ENOTCONN;
    }

    len = snprintf(buf, sizeof(buf),
                   "{\"event\":\"%s\",\"status\":\"%s\"}",
                   name, status);

    LOG_INF("Event: %s=%s", name, status);
    return ble_send(buf, len);
}

bool ble_is_connected(void)
{
    return ble_ctx.conn != NULL;
}

bool ble_is_notify_enabled(void)
{
    return ble_ctx.notify_enabled;
}

unsigned int ble_bond_count(void)
{
    unsigned int bond_count = 0;
    bt_foreach_bond(BT_ID_DEFAULT, count_bond_cb, &bond_count);
    return bond_count;
}

bool ble_is_bonded(void)
{
    return ble_bond_count() != 0;
}

int ble_get_bond_addr(char *addr_buf, size_t len)
{
    if (!addr_buf || len < BT_ADDR_STR_LEN) {
        return -EINVAL;
    }
    addr_buf[0] = '\0';
    struct bt_conn *conn = current_conn_ref();
    if (!conn) {
        return -ENOENT;
    }
    const bt_addr_le_t *peer = bt_conn_get_dst(conn);
    if (bt_le_bond_exists(BT_ID_DEFAULT, peer)) {
        bt_addr_to_str(&peer->a, addr_buf, len);
    }
    bt_conn_unref(conn);
    return addr_buf[0] ? 0 : -ENOENT;
}

int ble_get_mac_str(char *buf, size_t len)
{
    if (buf == NULL || len < 18) {
        return -EINVAL;
    }

    /* Own identity (public) address — the MAC the phone sees. */
    bt_addr_le_t addrs[1];
    size_t count = ARRAY_SIZE(addrs);
    bt_id_get(addrs, &count);
    if (count == 0) {
        return -ENODATA;
    }

    bt_addr_le_to_str(&addrs[0], buf, len);   /* "xx:..:xx (public)" */
    char *sp = strchr(buf, ' ');
    if (sp) {
        *sp = '\0';                           /* keep just the MAC */
    }
    return 0;
}

int ble_clear_bonds(void)
{
    return bt_unpair(BT_ID_DEFAULT, NULL);
}

struct bt_conn *ble_get_connection(void)
{
    return ble_ctx.conn;
}

uint16_t ble_get_mtu(struct bt_conn *conn)
{
    if (!conn) {
        return 23;  /* Default BLE ATT MTU */
    }
    return bt_gatt_get_mtu(conn);
}

const char *ble_get_device_name(void)
{
    return ble_ctx.device_name;
}

char *ble_get_response_buffer(void)
{
    return response_buffer;
}

size_t ble_get_response_buffer_size(void)
{
    return sizeof(response_buffer);
}

int ble_send_response_buffer(size_t len)
{
    if (len == 0 || len >= sizeof(response_buffer)) {
        return -EINVAL;
    }

    /* Null-terminate for safety */
    response_buffer[len] = '\0';

    return ble_send((uint8_t *)response_buffer, len);
}

void ble_adv_restart_fast(void)
{
    if (!advertising_ready || ble_is_connected()) {
        return;
    }

    /* If already fast advertising, just extend the timeout */
    if (is_fast_adv) {
	k_work_reschedule(&adv_timeout_work, K_MSEC(ADV_FAST_TIMEOUT_MS));
	LOG_INF("fast adv (extend)");
	return;
    }

    bt_le_adv_stop();
    int err = bt_le_adv_start(&adv_param_fast, ad, ARRAY_SIZE(ad),
				      sd, ARRAY_SIZE(sd));
    if (err && err != -EALREADY) {
	LOG_ERR("fast adv restart failed: %d", err);
    } else {
	LOG_INF("fast adv (button)");
	is_fast_adv = true;
    }

    /* Re-schedule switch to slow advertising */
    k_work_reschedule(&adv_timeout_work, K_MSEC(ADV_FAST_TIMEOUT_MS));
}

void ble_activity_refresh(void)
{
    if (ble_ctx.conn) {
	k_work_reschedule(&inactivity_work,
			  K_MSEC(BLE_INACTIVITY_TIMEOUT_MS));
    }
}
