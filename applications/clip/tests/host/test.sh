#!/usr/bin/env bash
set -euo pipefail
cd "$(dirname "$0")/../.."
out=$(mktemp -d)
trap 'rm -rf "$out"' EXIT
"${CC:-cc}" -std=c11 -Wall -Wextra -Werror -fsanitize=address,undefined \
  -fno-omit-frame-pointer -Iinclude tests/host/upload_config_test.c \
  src/upload_config.c -o "$out/config-test"
"$out/config-test"
sed -n -e '/^static int resolve_peer(/,/^}/p' \
  -e '/^static int prepare_peer(/,/^}/p' src/upload_dtls.c > "$out/upload_dns.inc"
"${CC:-cc}" -std=gnu11 -Wall -Wextra -Werror -fsanitize=address,undefined \
  -fno-omit-frame-pointer -Iinclude -I"$out" tests/host/upload_dns_test.c -o "$out/dns-test"
"$out/dns-test"
"${CC:-cc}" -std=c11 -Wall -Wextra -Werror -fsanitize=address,undefined \
  -fno-omit-frame-pointer -Iinclude tests/host/ota_gate_test.c \
  src/ota_gate.c -o "$out/ota-test"
"$out/ota-test"
sed -n -e '/^static void security_request_handler(/,/^}/p' \
  -e '/^static void security_timeout_handler(/,/^}/p' \
  -e '/^static void show_passkey(/,/^}/p' src/ble.c > "$out/pairing_callbacks.inc"
"${CC:-cc}" -std=c11 -Wall -Wextra -Werror -Wno-unused-parameter \
  -fsanitize=address,undefined -fno-omit-frame-pointer -I"$out" \
  tests/host/ble_pairing_test.c -o "$out/ble-pairing-test"
"$out/ble-pairing-test"
sed -n -e '/^static int wifi_wait_ready(void)$/,/^}/p' \
  -e '/^static int wifi_rpu_cold_boot(struct net_if \*iface)$/,/^}/p' \
  -e '/^static int wifi_iface_up(struct net_if \*iface)$/,/^}/p' \
  src/wifi.c > "$out/wifi_ready.inc"
"${CC:-cc}" -std=c11 -Wall -Wextra -Werror -Wno-unused-parameter \
  -fsanitize=address,undefined -fno-omit-frame-pointer -I"$out" \
  tests/host/wifi_ready_test.c -o "$out/wifi-ready-test"
"$out/wifi-ready-test"
"${CC:-cc}" -std=c11 -Wall -Wextra -Werror -fsanitize=address,undefined \
  -fno-omit-frame-pointer -Itests/host/posix -Iinclude tests/host/relay_test.c \
  src/upload_relay.c -o "$out/relay-test"
"$out/relay-test"
