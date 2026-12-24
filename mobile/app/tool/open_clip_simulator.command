#!/bin/bash
# Start an already installed, dedicated Debug Runner. No record or flash capability.
set -euo pipefail
umask 077
cd "$(dirname "$0")/../../.."
export DEVELOPER_DIR="${DEVELOPER_DIR:-/Applications/Xcode.app/Contents/Developer}"
work="${WORK:-$PWD/build-work}"
die() { printf '%s\n' "$1" >&2; exit 1; }
case "${1:-}" in ""|--check) ;; *) die 'Usage: open_clip_simulator.command [--check]' ;; esac
check=0
[[ ${1:-} != --check ]] || check=1
sim="${SIM:-$(cat "$work/sim-id" 2>/dev/null || true)}"
name="${CLIP_NAME:-$(cat "$work/clip-name" 2>/dev/null || true)}"
[[ "$sim" =~ ^[[:xdigit:]]{8}-[[:xdigit:]]{4}-[[:xdigit:]]{4}-[[:xdigit:]]{4}-[[:xdigit:]]{12}$ && -n "$name" ]] ||
    die '请按 mobile/app/tool/README.md 选择模拟器和 Clip。'
py="$work/venv/bin/python"
[[ -x "$py" ]] || py=python3
bridge=mobile/app/tool/clip_ble_bridge.py
pidfile="$work/bridge-pid"
bundle=cc.costore.memora.clip

show_selected_simulator() {
    local hub="$DEVELOPER_DIR/../Applications/DeviceHub.app"
    if [[ -d "$hub" ]]; then
        # Xcode 27 hosts the simulator inside Device Hub. simctl targets the
        # exact UDID even if another sidebar item was previously selected.
        open -a "$hub"
        printf '请在 Device Hub 选择测试模拟器（%s）。\n' "$sim"
    else
        open -a Simulator --args -CurrentDeviceUDID "$sim"
    fi
}

if ! xcrun simctl list devices booted | grep -Fq "($sim)"; then
    [[ "$check" = 0 ]] || die '所选模拟器没有启动。'
    xcrun simctl boot "$sim"
    xcrun simctl bootstatus "$sim"
fi
data=$(xcrun simctl get_app_container "$sim" "$bundle" data) ||
    die '未找到主 App。请先按 mobile/app/tool/README.md 安装。'
cache="$data/Library/Caches/clip-bridge.json"
preview_ready() {
    # A fresh mtime alone cannot distinguish a healthy bridge from an
    # incomplete cache after an app update. Never print the rendezvous.
    "$py" - "$cache" <<'PY'
import base64, json, os, re, socket, ssl, sys, time
from pathlib import Path

p = Path(sys.argv[1])
try:
    st = p.lstat()
    if (p.is_symlink() or not p.is_file() or st.st_uid != os.getuid() or
            st.st_mode & 0o077 or st.st_size > 65536 or
            not 0 <= time.time() - st.st_mtime < 23 * 3600):
        sys.exit(1)
    cfg = json.loads(p.read_bytes())
    if (cfg["provision"] is not True or cfg["probe"] is not True or
            not re.fullmatch("[0-9a-f]{64}", cfg["token"]) or
            type(cfg["port"]) is not int or not 0 < cfg["port"] < 65536 or
            not isinstance(cfg["packages"], list)):
        sys.exit(1)
    for package in cfg["packages"]:
        file = package["file"]
        if (package["enabled"] is not False or
                not re.fullmatch(r"clip-ota-[A-Za-z0-9_-]+/clip-\d+\.\d+\.\d+-\d+\.(bin|zip)", file) or
                not (p.parent / file).is_file()):
            sys.exit(1)
    # Check just TLS so an already authenticated Runner retains its session.
    context = ssl.SSLContext(ssl.PROTOCOL_TLS_CLIENT)
    context.load_verify_locations(cadata=base64.b64decode(cfg["cert"], validate=True))
    with socket.create_connection(("127.0.0.1", cfg["port"]), timeout=3) as conn:
        with context.wrap_socket(conn, server_hostname="127.0.0.1"):
            pass
except (OSError, ValueError, KeyError, TypeError, RecursionError):
    sys.exit(1)
PY
}
pid=$(cat "$pidfile" 2>/dev/null || true)
if [[ "$pid" =~ ^[0-9]+$ ]] && [[ "$pid" -gt 1 ]] && kill -0 "$pid" 2>/dev/null; then
    args=$(ps -ww -p "$pid" -o command=)
    [[ "$args" == *" $bridge --simulator $sim --name $name --probe --provision"* &&
       "$args" != *" --o"* && "$args" != *" --r"* ]] ||
        die '已有其他进程或不同模式的桥。为保留现有会话，未修改。'
    if preview_ready; then
        echo '主 App 已安装，当前桥允许受确认的配网和授权，录音控制及刷写已关闭。'
        if [[ "$check" = 0 ]]; then
            show_selected_simulator
            xcrun simctl launch "$sim" "$bundle"
        fi
        exit 0
    fi
    [[ "$check" = 0 ]] || die '蓝牙桥配置缺失、过期或无法验证。请重新打开启动脚本。'
    # Only retire the verified preview bridge for this simulator.
    kill -TERM "$pid"
    for ((i=0; i<30; i++)); do
        kill -0 "$pid" 2>/dev/null || break
        sleep 0.2
    done
    if kill -0 "$pid" 2>/dev/null; then die '旧桥正在退出，请稍后再试。'; fi
fi
[[ "$check" = 0 ]] || die '蓝牙桥未启动。'
mkdir -p "$work/logs"
log=$(mktemp "$work/logs/clip-bridge.XXXXXX")
args=("$bridge" --simulator "$sim" --name "$name" --probe --provision)
for v in 1.3.0 1.4.0; do
    for suffix in signed.bin ota.zip; do
        file="$work/ota/clip-$v-production-$suffix"
        if [[ -f "$file" ]]; then args+=(--preview-image "$file"); fi
    done
done
nohup "$py" -u "${args[@]}" </dev/null >"$log" 2>&1 &
pid=$!
printf '%s\n' "$pid" >"$pidfile"
for ((i=0; i<100; i++)); do
    kill -0 "$pid" 2>/dev/null || die '蓝牙桥启动失败。请检查 Python 依赖、Mac 蓝牙和模拟器。'
    if grep -q '^Clip BLE bridge ready' "$log"; then
        show_selected_simulator
        xcrun simctl launch --terminate-running-process "$sim" "$bundle"
        echo '已启动。请在主 App 中核对设备版本。'
        exit 0
    fi
    sleep 0.2
done
kill -TERM "$pid" 2>/dev/null || true
die '启动超时。请检查模拟器状态。'
