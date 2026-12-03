#!/usr/bin/env python3
"""Lokaler Secret- und PII-Scan fuer das Kernfield-Projekt.

Scannt den Arbeitsbaum (und optional mit --git die komplette Git-Historie)
auf Passwoerter, Tokens, API-Keys sowie personenbezogene Systemdaten
(E-Mails, MAC-Adressen, Seriennummern, Hostnamen, Home-Pfade, private IPs).

Gefundene Werte werden immer maskiert ausgegeben (nur Anfang/Ende sichtbar).

Aufruf:
  python3 Scripts/check_secrets.py            # Arbeitsbaum
  python3 Scripts/check_secrets.py --git      # zusaetzlich Git-Verlauf (alle Blobs + Commit-Messages)

Exit-Code: 1 wenn Secrets oder Scan-Fehler gefunden wurden, sonst 0.
PII-Funde werden als Warnungen ausgegeben, setzen aber keinen Fehler-Exit.
"""
import argparse
import os
import re
import subprocess
import sys
from collections import Counter

SKIP_DIRS = {".git", "Build", "DerivedData", "__pycache__",
             "temp@Kernfield", "archive@Kernfield"}
SKIP_EXTS = {".png", ".jpg", ".jpeg", ".gif", ".icns", ".pdf", ".zip", ".gz",
             ".tgz", ".dylib", ".o", ".a", ".ds_store", ".xcassets"}
MAX_BYTES = 8 * 1024 * 1024

SECRET_PATTERNS = [
    ("private-key-block", re.compile(rb"-----BEGIN [A-Z0-9 ]*PRIVATE KEY-----")),
    ("aws-access-key", re.compile(rb"\b(AKIA|ASIA|ABIA|ACCA)[0-9A-Z]{16}\b")),
    ("github-token", re.compile(rb"\b(gh[pousr]_[A-Za-z0-9]{20,}|github_pat_[A-Za-z0-9_]{22,})\b")),
    ("openai-key", re.compile(rb"\bsk-(proj-)?[A-Za-z0-9_-]{20,}\b")),
    ("slack-token", re.compile(rb"\bxox[baprs]-[A-Za-z0-9-]{10,}\b")),
    ("google-api-key", re.compile(rb"\bAIza[0-9A-Za-z_\-]{35}\b")),
    ("stripe-live-key", re.compile(rb"\b[sr]k_live_[0-9A-Za-z]{16,}\b")),
    ("jwt", re.compile(rb"\beyJ[A-Za-z0-9_\-]{10,}\.[A-Za-z0-9_\-]{10,}\.[A-Za-z0-9_\-]{10,}\b")),
    ("ssh-public-key", re.compile(rb"\bssh-(rsa|ed25519|dss) AAAA[0-9A-Za-z+/=]{20,}")),
    ("bearer-token", re.compile(rb"(?i)bearer [A-Za-z0-9._\-]{20,}")),
    ("generic-secret-assign", re.compile(
        rb"(?i)(password|passwd|pwd|secret|api[_-]?key|apikey|access[_-]?key|access[_-]?token|auth[_-]?token|"
        rb"client[_-]?secret|private[_-]?token|session[_-]?key|encryption[_-]?key)\s*[:=]\s*[\"']?[^)\s,;\"']{6,}")),
]

PII_PATTERNS = [
    ("email", re.compile(rb"[A-Za-z0-9._%+\-]+@[A-Za-z0-9.\-]+\.[A-Za-z]{2,}")),
    ("mac-address", re.compile(rb"\b[0-9A-Fa-f]{2}(:[0-9A-Fa-f]{2}){5}\b")),
    ("user-home-path", re.compile(rb"/Users/[A-Za-z0-9._\-]+")),
    ("serial-number", re.compile(rb"(?i)serial\s*(number|nr|no\.?|#)?\s*[:=]\s*[A-Z0-9][A-Z0-9\-]{5,}")),
    ("hw-uuid-keyword", re.compile(rb"(?i)IOPlatform(SerialNumber|UUID)")),
    ("system-profiler", re.compile(rb"(?i)system_profiler|ioreg\s+-l|ioreg\s+-rd1")),
    ("hostname-mac", re.compile(rb"(?i)\b(MacBook\s?Pro|MacBook\s?Air|iMac|Mac\s?mini|Mac\s?Studio|MacPro)[A-Za-z0-9\-.]*\b")),
    ("private-ip", re.compile(rb"\b(192\.168\.\d{1,3}\.\d{1,3}|10\.\d{1,3}\.\d{1,3}\.\d{1,3}|172\.(1[6-9]|2\d|3[01])\.\d{1,3}\.\d{1,3})\b")),
    ("hw-model-id", re.compile(rb"\b(Mac\d{1,2},\d{1,2}|iMac\d{1,2},\d{1,2}|MacBook\d{1,2},\d{1,2})\b")),
]


def mask(raw: bytes) -> str:
    s = raw.decode("utf-8", "replace")
    if len(s) <= 8:
        return s[:2] + "***"
    return "%s...%s (len=%d)" % (s[:4], s[-2:], len(s))


class Scanner:
    def __init__(self):
        self.findings = []

    def scan_bytes(self, data: bytes, path: str, context: str):
        if not data:
            return
        for name, rx in SECRET_PATTERNS:
            for m in rx.finditer(data):
                self.findings.append(("SECRET", name, path, context, mask(m.group(0))))
        for name, rx in PII_PATTERNS:
            for m in rx.finditer(data):
                self.findings.append(("PII", name, path, context, mask(m.group(0))))

    def scan_file(self, path: str, context: str):
        try:
            if os.path.getsize(path) > MAX_BYTES:
                return
            with open(path, "rb") as f:
                self.scan_bytes(f.read(), path, context)
        except OSError:
            pass

    def walk_tree(self, root: str):
        for dirpath, dirnames, filenames in os.walk(root):
            dirnames[:] = [d for d in dirnames if d not in SKIP_DIRS]
            for fn in filenames:
                if os.path.splitext(fn)[1].lower() in SKIP_EXTS:
                    continue
                self.scan_file(os.path.join(dirpath, fn), "tree")

    def scan_git_history(self, repo: str):
        try:
            out = subprocess.run(
                ["git", "-C", repo, "cat-file", "--batch-all-objects", "--batch-check"],
                capture_output=True, text=True, timeout=600).stdout
            blobs = [l.split()[0] for l in out.splitlines()
                     if len(l.split()) >= 2 and l.split()[1] == "blob"]
            for sha in blobs:
                data = subprocess.run(["git", "-C", repo, "cat-file", "blob", sha],
                                      capture_output=True, timeout=60).stdout
                if len(data) <= MAX_BYTES:
                    self.scan_bytes(data, "git-blob:" + sha[:12], "git-history")
            log = subprocess.run(
                ["git", "-C", repo, "log", "--all", "--format=%H%n%B%n---"],
                capture_output=True, text=True, timeout=120).stdout
            self.scan_bytes(log.encode(), "git-commit-messages", "git-history")
        except Exception as e:  # noqa: BLE001
            self.findings.append(("ERROR", "git-history", repo, "git-history", str(e)))


def main() -> int:
    ap = argparse.ArgumentParser()
    ap.add_argument("--root", default=None,
                    help="Wurzelverzeichnis (Default: Repo-Root = Elternordner von Scripts/)")
    ap.add_argument("--git", action="store_true", help="auch Git-Verlauf scannen")
    args = ap.parse_args()

    root = args.root or os.path.dirname(os.path.dirname(os.path.abspath(__file__)))
    sc = Scanner()
    sc.walk_tree(root)
    if args.git:
        sc.scan_git_history(root)

    seen = set()
    uniq = []
    for f in sc.findings:
        key = (f[0], f[1], f[2], f[4])
        if key not in seen:
            seen.add(key)
            uniq.append(f)

    for f in sorted(uniq, key=lambda x: (x[0], x[1], x[2])):
        print("[%s] %s\n  path: %s\n  ctx: %s\n  value: %s" % f)

    secrets = [f for f in uniq if f[0] == "SECRET"]
    errors = [f for f in uniq if f[0] == "ERROR"]
    print("\n== Summary ==")
    c = Counter((f[0], f[1]) for f in uniq)
    for k, v in sorted(c.items()):
        print(k, v)
    print("raw=%d unique=%d secrets=%d pii=%d errors=%d"
          % (len(sc.findings), len(uniq), len(secrets),
             sum(1 for f in uniq if f[0] == "PII"), len(errors)))
    return 1 if secrets or errors else 0


if __name__ == "__main__":
    sys.exit(main())
