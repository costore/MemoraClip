"""Controller for TLS integration tests. Never log the credential or grant."""
from contextlib import contextmanager
import hashlib
import ipaddress
import os
from pathlib import Path
import re
import stat
import sys

sys.path.insert(0, str(Path(__file__).resolve().parents[1] / "deploy"))
from tls_client import authenticate, connect, endpoint, exchange


def upload_host():
    host, _ = endpoint(os.environ["CLIP_PUBLIC_ORIGIN"])
    if host not in ("clip.costore.cc", "127.0.0.1"):
        raise ValueError("unexpected test route")
    # with_controller keeps control on loopback, but its isolated firmware
    # queue fixture binds UDP to the selected local network interface.
    nic = os.environ.get("CLIP_TEST_QUEUE_BIND")
    if host == "127.0.0.1" and nic:
        if nic != os.environ["CLIP_SERVER_IPV4"]:
            raise ValueError("isolated test target mismatch")
        return str(ipaddress.IPv4Address(nic))
    return host


def synthetic_device():
    value = os.environ['CLIP_TEST_DEVICE']
    if not re.fullmatch(r'feed[0-9a-f]{12}', value):
        raise RuntimeError("expected an isolated synthetic device")
    return value


class Controller:
    def __init__(self):
        private = Path(os.environ["CLIP_TEST_PRIVATE"])
        self.origin = os.environ["CLIP_PUBLIC_ORIGIN"]
        self.api_origin = os.environ.get("CLIP_API_ORIGIN", self.origin)
        endpoint(self.origin)
        host, _ = endpoint(self.api_origin)
        if self.api_origin != self.origin and host != '127.0.0.1':
            raise RuntimeError('unexpected control endpoint')
        self.ca = private / 'tunnel-ca.pem' if host == '127.0.0.1' else None
        path = Path(os.environ["CLIP_TEST_CONTROLLER_FILE"])
        info = path.lstat()
        if not stat.S_ISREG(info.st_mode) or info.st_mode & 0o077 or info.st_uid != os.getuid():
            raise RuntimeError("private controller file required")
        token = path.read_text().strip()
        if not re.fullmatch('[0-9a-f]{64}', token):
            raise RuntimeError('invalid test credential')
        self._seed = token

    @contextmanager
    def session(self):
        with connect(self.api_origin, self.ca) as conn:
            authenticate(conn, self._seed)
            def call(name, **args):
                reply = exchange(conn, {**args, "v": 1, "cmd": name})
                if not reply["ok"]:
                    raise RuntimeError(name + " rejected")
                return reply['data']
            yield call

    def api(self, name, **args):
        with self.session() as call:
            return call(name, **args)

    def target(self):
        target = self.api("target")
        if (target["trust"] != "dtls12-psk-aes128ccm" or
                target['server'] != os.environ['CLIP_SERVER_IPV4'] or
                target['port'] != int(os.environ.get('CLIP_UDP_PORT', '443'))):
            raise RuntimeError("unexpected destination")
        return target

    def grant(self, device, target, rotate=""):
        if device != synthetic_device():
            raise RuntimeError("only a synthetic device is allowed")
        return self.api("grant", server=target["server"], port=target["port"], permission="clip.upload",
                        device=device, **({"rotate_scope": rotate} if rotate else {}))

    def revoke(self, device):
        if device != synthetic_device():
            raise RuntimeError("only a synthetic device is allowed")
        return self.api("revoke", device=device)


if __name__ == '__main__':
    from base64 import b64decode
    control = Controller()
    target = control.target()
    device = synthetic_device()
    try:
        grant = control.grant(device, target)
        if grant["expires"] - grant["issued"] != 365*86400:
            raise RuntimeError("unexpected grant lifetime")
        view = control.api("grant_status", device=device)
        if not view["pending"] or "key" in view or "handle" in view:
            raise RuntimeError("incorrect pending state or leaked secret")
        if len(sys.argv) == 2:
            with control.session() as call:
                info = call('firmware_info')
                data = bytearray()
                while len(data) < info["bytes"]:
                    row = call("firmware_read", sha256=info["sha256"], offset=len(data))
                    chunk = b64decode(row["base64"], validate=True)
                    if row['offset'] != len(data) or not 0 < len(chunk) <= 49152:
                        raise RuntimeError("unexpected firmware chunk")
                    data.extend(chunk)
                if data != Path(sys.argv[1]).read_bytes() or hashlib.sha256(data).hexdigest() != info["sha256"]:
                    raise RuntimeError("firmware mismatch")
            print("Firmware downloaded via TLS", info['version'], len(data), info['sha256'])
    finally:
        control.revoke(device)
    print("TLS grant issued for 365 days and revoked")
