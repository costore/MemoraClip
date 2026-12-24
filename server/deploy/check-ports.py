#!/usr/bin/env python3
"""Read-only remote preflight for the dedicated Compose project."""
import ipaddress
import json
from pathlib import Path
import subprocess
import sys


def output(*args):
    return subprocess.check_output(args, text=True)


def check():
    live = sys.argv[-1] == "--live"
    project = "server"
    bind, udp, api_bind, tcp = sys.argv[1:-1] if live else sys.argv[1:]
    wanted = {"tcp": (str(ipaddress.IPv4Address(api_bind)), int(tcp)),
              "udp": (str(ipaddress.IPv4Address(bind)), int(udp))}
    if any(not 1 <= port <= 65535 for _, port in wanted.values()):
        sys.exit("Invalid port")
    base = Path.home() / project
    marker = base / ".clip-instance"
    if base.is_symlink() or (base.exists() and not marker.is_file() and any(base.iterdir())):
        sys.exit("Unrecognized deployment directory")
    for name in (".clip-instance", "data", "private", "releases", ".env", "private/api", "firmware", "bench",
                 "private/acme", "private/issued", "private/acme/account.pem",
                 "compose.yaml", "previous.env", "previous.yaml"):
        if (base / name).is_symlink():
            sys.exit("Refusing symlink in deployment directory")
    docker = ["sudo", "-n", "docker"]
    own = set()
    running = set()
    mapped = set()
    ids = output(*docker, "ps", "-aq", "--filter",
                 "label=com.docker.compose.project=" + project).splitlines()
    for cid in ids:
        # Do not dump the container environment, which may contain secrets.
        fmt = '{{json .Config.Labels}}|{{json .NetworkSettings.Ports}}|{{json .State.Running}}'
        labels, ports, up = map(json.loads, output(*docker, "inspect", "--format", fmt, cid).split("|", 2))
        if not marker.is_file() or labels.get("com.docker.compose.project.working_dir") != str(base):
            sys.exit("Compose project already in use")
        service = labels.get("com.docker.compose.service")
        if service != project or (up and service in running):
            sys.exit("Unexpected service in Compose project")
        if up:
            if live:
                # Count processes, not worker threads. Never request process arguments.
                rows = output(*docker, "top", cid, "-eo", "pid,comm").splitlines()[1:]
                workers = [line.split() for line in rows if line.strip()]
                if (len(workers) != 1 or len(workers[0]) != 2 or not workers[0][0].isdigit()
                        or workers[0][1] != "server"):
                    sys.exit("Expected exactly one server process in the Clip container")
            running.add(service)
        for internal, entries in (ports or {}).items():
            proto = internal.split("/")[1]
            for p in entries or ():
                own.add((proto, p["HostIp"], int(p["HostPort"])))
                if up:
                    mapped.add((internal, p["HostIp"], int(p["HostPort"])))
    if live:
        expected = {("8443/tcp", *wanted["tcp"]), (f'{wanted["udp"][1]}/udp', *wanted["udp"])}
        if running != {project}:
            sys.exit("Expected services are not running")
        if expected != mapped:
            sys.exit("Running TCP/UDP mappings differ from requested test endpoints")
    for line in output("ss", "-Hlnut").splitlines():
        fields = line.split()
        proto = fields[0]
        if proto not in wanted:
            continue
        addr, p = fields[4].rsplit(":", 1)
        addr = addr.strip("[]").split("%")[0]
        ip, port = wanted[proto]
        if int(p) != port or (proto, addr, port) in own:
            continue
        if ip == "0.0.0.0" or addr in (ip, "*", "0.0.0.0", "::"):
            sys.exit("Requested %s port already in use" % proto)
    print("Deployment directory, Compose project and requested TCP/UDP binds verified")
    if live:
        print("Single server process verified")


if __name__ == "__main__":
    check()
