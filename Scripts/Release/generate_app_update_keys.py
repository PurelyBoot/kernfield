#!/usr/bin/env python3
"""Generate an Ed25519 keypair for Kernfield app-update feed signing."""

from __future__ import annotations

import argparse
import base64
import subprocess
import sys
from pathlib import Path


def raw_private(pem: Path) -> bytes:
    der = subprocess.check_output(["openssl", "pkey", "-in", str(pem), "-outform", "DER"])
    if der[-34] != 0x04 or der[-33] != 0x20:
        raise ValueError("Unerwartetes Ed25519-Private-Key-Format")
    return der[-32:]


def raw_public(pem: Path) -> bytes:
    der = subprocess.check_output(
        ["openssl", "pkey", "-in", str(pem), "-pubout", "-outform", "DER"]
    )
    if der[-35] != 0x03 or der[-34] != 0x21 or der[-33] != 0x00:
        raise ValueError("Unerwartetes Ed25519-Public-Key-Format")
    return der[-32:]


def main(argv: list[str] | None = None) -> int:
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("--out-dir", type=Path, required=True)
    args = parser.parse_args(argv)
    args.out_dir.mkdir(parents=True, exist_ok=True)
    private = args.out_dir / "app_update_ed25519_private.pem"
    public = args.out_dir / "app_update_ed25519_public.pem"
    if private.exists() or public.exists():
        print("FEHLER: Zieldateien existieren bereits — Abbruch.", file=sys.stderr)
        return 1
    subprocess.check_call(["openssl", "genpkey", "-algorithm", "Ed25519", "-out", str(private)])
    subprocess.check_call(["openssl", "pkey", "-in", str(private), "-pubout", "-out", str(public)])
    pub_b64 = base64.b64encode(raw_public(private)).decode("ascii")
    print(f"Private key: {private}")
    print(f"Public key:  {public}")
    print(f"Embed in AppUpdateTrust.embeddedPublicKeyBase64:\n{pub_b64}")
    print("Private key niemals committen oder in die App legen.")
    return 0


if __name__ == "__main__":
    sys.exit(main())
