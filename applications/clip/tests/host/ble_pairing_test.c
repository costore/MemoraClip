/* Drive the production BLE security callbacks with a deterministic work queue. */
#include <assert.h>
#include <errno.h>
#include <stdbool.h>
#include <stdio.h>
#include <string.h>

struct bt_conn { bool known; };
struct k_work { int unused; };
static struct bt_conn saved = {true}, fresh = {false}, *current;
static struct k_work security_timeout_work;
static int now, due, requested, prompts, disconnects;
static bool encrypted;

#define BT_ID_DEFAULT 0
#define BT_SECURITY_L2 2
#define BT_SECURITY_L4 4
#define BT_HCI_ERR_AUTH_FAIL 5
#define K_SECONDS(n) ((n) * 1000)
#define LOG_WRN(...) ((void)0)
#define snprintk snprintf
#define bt_conn_get_dst(c) (c)
#define bt_le_bond_exists(id, c) ((c)->known)
#define k_work_schedule(w, t) ((void)(due > now ? due : (due = now + (t))))
#define k_work_reschedule(w, t) ((void)(due = now + (t)))
#define k_work_delayable_remaining_get(w) (due > now ? due - now : 0)
static struct bt_conn *current_conn_ref(void) { return current; }
static unsigned int ble_control_epoch(void) { return encrypted; }
static void bt_conn_unref(struct bt_conn *c) { assert(c); }
static int bt_conn_set_security(struct bt_conn *c, int level)
{
    assert(c == current);
    requested = level;
    return 0;
}
static int bt_conn_disconnect(struct bt_conn *c, int reason)
{
    assert(c == current && reason == BT_HCI_ERR_AUTH_FAIL);
    ++disconnects;
    return 0;
}
static void display_post_notice(const char *title, const char *digits)
{
    assert(!strcmp(title, "Pair Clip") && strlen(digits) == 6);
    ++prompts;
}

#include "pairing_callbacks.inc"

int main(void)
{
    (void)security_timeout_work;
    current = &saved;
    security_request_handler(NULL);
    assert(requested == BT_SECURITY_L2 && due == 10000);
    /* A reinstalled phone can start pairing while a bond still exists on Clip. */
    now = 1050;
    show_passkey(current, 1234);
    assert(prompts == 1 && due == now + 60000);
    now = 10000;
    security_timeout_handler(NULL); /* already queued before reschedule */
    assert(disconnects == 0);
    now = 14500;
    encrypted = true;
    security_timeout_handler(NULL);
    assert(!disconnects);

    /* The display callback can precede the queued security request. */
    encrypted = false;
    due = 0;
    show_passkey(current, 1234);
    int deadline = due;
    now += 300;
    security_request_handler(NULL);
    assert(due == deadline && requested == BT_SECURITY_L2);
    now = deadline;
    security_timeout_handler(NULL);
    assert(disconnects == 1);

    /* Keep the short timeout for silent peers and protect new pairing. */
    due = 0;
    security_request_handler(NULL);
    assert(due == now + 10000);
    now = due;
    security_timeout_handler(NULL);
    assert(disconnects == 2);
    due = 0;
    current = &fresh;
    security_request_handler(NULL);
    assert(requested == BT_SECURITY_L4 && due == now + 60000);
    now += 500;
    show_passkey(&saved, 1234); /* stale callback */
    assert(prompts == 2 && due == now + 59500);
    show_passkey(current, 1234);
    assert(prompts == 3 && due == now + 60000);
    puts("BLE re-pairing, timeout order, stale callbacks and fresh pairing PASS");
    return 0;
}
