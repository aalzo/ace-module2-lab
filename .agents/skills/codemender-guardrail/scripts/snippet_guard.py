#!/usr/bin/env python3
"""Snippet-marker and raw-SQL guard for CodeMender fixes.

Compares each changed source file against a base ref:
  * every `// vuln-code-snippet <kind> [challenges...]` marker must survive
    (same kind + challenge set, same count) - they drive the Refactoring Safety
    Net and the in-app coding challenges;
  * the number of string-interpolated `sequelize.query(`...${...}`...)` calls
    must not grow (and is reported, so a SQL-injection fix is visible).

Usage: snippet_guard.py <base-ref> [file ...]   (default files: changed *.ts)
Prints JSON; exit 0 = PASS, 1 = FAIL.
"""
from __future__ import annotations

import collections
import json
import re
import subprocess
import sys

MARKER = re.compile(r"//[ \t]*vuln-code-snippet[ \t]+([a-z-]+)((?:[ \t]+[A-Za-z0-9_]+)*)")
RAW_SQL = re.compile(r"sequelize\.query\(\s*`[^`]*\$\{")


def git(*args: str) -> str:
    return subprocess.run(["git", *args], capture_output=True, text=True, check=False).stdout


def markers(text: str) -> collections.Counter:
    c: collections.Counter = collections.Counter()
    for m in MARKER.finditer(text):
        c[(m.group(1), " ".join(sorted(m.group(2).split())))] += 1
    return c


def main() -> int:
    base = sys.argv[1] if len(sys.argv) > 1 else "origin/factory/main"
    files = sys.argv[2:] or [
        f for f in git("diff", "--name-only", base, "--").split() if f.endswith((".ts", ".js"))
    ]
    report = {"base": base, "files": {}, "ok": True}
    for f in files:
        before = git("show", f"{base}:{f}")
        try:
            after = open(f, encoding="utf-8").read()
        except FileNotFoundError:
            after = ""
        mb, ma = markers(before), markers(after)
        lost = mb - ma
        added = ma - mb
        rb, ra = len(RAW_SQL.findall(before)), len(RAW_SQL.findall(after))
        ok = not lost and ra <= rb
        report["files"][f] = {
            "markers_before": sum(mb.values()),
            "markers_after": sum(ma.values()),
            "lost_markers": [f"{k} {c}".strip() for (k, c), n in lost.items() for _ in range(n)],
            "added_markers": [f"{k} {c}".strip() for (k, c), n in added.items() for _ in range(n)],
            "raw_sql_before": rb,
            "raw_sql_after": ra,
            "ok": ok,
        }
        report["ok"] = report["ok"] and ok
    print(json.dumps(report, indent=2))
    return 0 if report["ok"] else 1


if __name__ == "__main__":
    sys.exit(main())
