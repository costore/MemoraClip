#!/usr/bin/env python3
"""Enable the existing account only on explicit request. Never copy private keys."""
import os
from pathlib import Path
import re
import stat
import sys


def owned(path, directory):
    st = path.lstat()
    kind = stat.S_ISDIR if directory else stat.S_ISREG
    if not kind(st.st_mode) or st.st_uid != os.geteuid() or st.st_mode & 0o077:
        raise ValueError("Unsafe renewal directory or key permissions")


def prepare(root, template, enable):
    marker = "    volumes:\n"
    if template.count(marker) != 1:
        raise ValueError("Unexpected Compose volume layout")
    current = (root / "compose.yaml").read_text()
    # A service-only release must retain an installed instance's required
    # grant identifier. Continue comparing the entire resulting template.
    required_id = "${CLIP_SERVER_IPV4:?required}"
    if required_id in current:
        template = template.replace("${CLIP_SERVER_IPV4:-}", required_id)
    managed = template.replace(marker, """      CLIP_ACME_ACCOUNT_FILE: /run/acme-account.pem
      CLIP_ACME_DIR: /run/issued
    volumes:
      - ./private/acme/account.pem:/run/acme-account.pem:ro
      - ./private/issued:/run/issued
""")
    if current not in (template, managed):
        raise ValueError("Refusing an unrelated change to the Compose configuration")
    if not enable and current == template:
        return template
    env = dict(line.split("=", 1) for line in (root / ".env").read_text().splitlines() if "=" in line)
    origin = env.get("CLIP_MCP_ORIGIN", "")
    if env.get("CLIP_TLS_PORT") != "443" or not re.fullmatch(
            r"https://(?:[a-z0-9][a-z0-9-]*\.)+[a-z]{2,63}", origin):
        raise ValueError("Automatic renewal requires a DNS name on TCP 443")
    private = root / "private"
    if private.is_symlink():
        raise ValueError("Invalid private directory")
    owned(private / "acme", True)
    owned(private / "acme/account.pem", False)
    issued = private / "issued"
    issued.mkdir(mode=0o700, exist_ok=True)
    owned(issued, True)
    for name in ("current.pem", "retry"):
        path = issued / name
        if path.exists() or path.is_symlink():
            owned(path, False)
    return managed


if __name__ == "__main__":
    root, template, opt_in = map(Path, sys.argv[1:])
    # Only the isolated release copy is changed. Activation keeps the previous
    # configuration until after the candidate passes its offline checks.
    template.write_text(prepare(root, template.read_text(), opt_in.is_file()))
