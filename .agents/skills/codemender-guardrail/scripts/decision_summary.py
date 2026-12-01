#!/usr/bin/env python3
"""Write the CodeMender decision summary (PR body + shared team artifact).

Reads $CM_RUN_DIR (triage.json, verify.json, fix-*.patch, optional review.md)
and writes $CM_RUN_DIR/decision.md, plus a copy under
/scion-volumes/scratchpad/reports/codemender-<run-id>.md when that exists.

Usage: decision_summary.py [--run-dir DIR] [--reviewer NAME] [--verdict PASS|FAIL] [--review-file FILE]
"""
from __future__ import annotations

import argparse
import json
import os
import re
import subprocess
import sys


def sh(*a: str) -> str:
    return subprocess.run(list(a), capture_output=True, text=True, check=False).stdout.strip()


def main() -> int:
    ap = argparse.ArgumentParser()
    ap.add_argument("--run-dir", default=os.environ.get("CM_RUN_DIR", ""))
    ap.add_argument("--reviewer", default="")
    ap.add_argument("--verdict", default="")
    ap.add_argument("--review-file", default="")
    args = ap.parse_args()
    run = args.run_dir
    if not run or not os.path.isdir(run):
        print("run dir not found; pass --run-dir or set CM_RUN_DIR", file=sys.stderr)
        return 2
    tri = json.load(open(os.path.join(run, "triage.json"))) if os.path.exists(os.path.join(run, "triage.json")) else {}
    ver = json.load(open(os.path.join(run, "verify.json"))) if os.path.exists(os.path.join(run, "verify.json")) else {}
    root = sh("git", "rev-parse", "--show-toplevel") or os.getcwd()
    for f in tri.get("findings", []):  # older triage files may carry absolute paths
        p = f.get("file") or ""
        if os.path.isabs(p):
            r = os.path.relpath(p, root)
            f["file"] = r if not r.startswith("..") else re.sub(r"^.*?/(routes/)", r"\1", p)
    sel = set(tri.get("selected") or [])
    fixed = [f for f in tri.get("findings", []) if f.get("id") in sel]
    counts = tri.get("counts", {})
    branch = sh("git", "rev-parse", "--abbrev-ref", "HEAD")
    head = sh("git", "rev-parse", "--short", "HEAD")
    stat = sh("git", "diff", "--stat", ver.get("base", "origin/factory/main") + "...HEAD")
    role = os.environ.get("FACTORY_ROLE", "codemender")
    agent = os.environ.get("SCION_AGENT_NAME", os.environ.get("HOSTNAME", role))

    md = ["## CodeMender remediation", ""]
    md += [f"Specialist `{role}` (agent `{agent}`) ran the CodeMender guardrail on `{tri.get('scan_path', 'routes')}` "
           f"(run `{tri.get('run_id', os.path.basename(run))}`, scan {tri.get('scan_seconds', '?')}s).", ""]
    md += ["### Security gate (before fix)", "",
           f"**Gate:** {'BLOCK' if tri.get('gate') == 'BLOCK' else 'PASS'} — {tri.get('high_critical', 0)} HIGH/CRITICAL of {tri.get('total', 0)} findings", "",
           "| Severity | Count |", "|---|---|"]
    for sev in ("CRITICAL", "HIGH", "MEDIUM", "LOW"):
        md.append(f"| {sev} | {counts.get(sev, 0)} |")
    md += ["", "### Finding fixed in this PR", ""]
    for f in fixed:
        md.append(f"- **{f['severity']}** — {f['title']} — `{f['file']}` (`{f['id']}`)")
    others = [f for f in tri.get("findings", []) if f.get("id") not in sel and f.get("severity") in ("CRITICAL", "HIGH")]
    if others:
        md += ["", f"Remaining HIGH/CRITICAL findings (follow-up, not in this PR): {len(others)}", ""]
        for f in others[:10]:
            md.append(f"- {f['severity']} — {f['title'][:90]} — `{f['file']}` (`{f['id'][:8]}`)")
    md += ["", "### How the fix was produced", "",
           "1. `cm init` / `cm init --verify`",
           f"2. `cm find {tri.get('scan_path', 'routes')} -y` → `cm report -f json` → `.github/scripts/cm_triage.py`",
           "3. `cm fix <FID> -y --bypass-warning -c <repo invariants>` → `.github/scripts/extract_cm_diff.py` → `git apply --check`",
           "4. Specialist repairs for repo invariants (snippet markers / RSN lock / exploit tests flipped to rejection tests), if needed",
           "5. `verify_fix.sh` (snippet guard, ESLint, RSN, server unit tests, targeted API tests)", ""]
    if ver:
        vmd = os.path.join(run, "verify.md")
        md += [open(vmd).read().strip() if os.path.exists(vmd) else f"Verification: {ver.get('verdict')}", ""]
    if args.reviewer or args.verdict or args.review_file:
        md += ["### Cross-family review", "", f"Reviewer `{args.reviewer or '?'}` verdict: **{args.verdict or '?'}**"]
        if args.review_file and os.path.exists(args.review_file):
            md += ["", "> " + open(args.review_file).read().strip().replace("\n", "\n> ")]
        md.append("")
    md += ["### Diff", "", f"Branch `{branch}` @ `{head}`", "", "```", stat or "(no committed diff yet)", "```", "",
           "Evidence (cm logs, report JSON, triage, patches, verify logs): `" + run + "`", "",
           "> `main` keeps the intentionally vulnerable lab template; this hardening lands on `factory/main` only."]
    text = "\n".join(md) + "\n"
    open(os.path.join(run, "decision.md"), "w").write(text)
    reports = "/scion-volumes/scratchpad/reports"
    if os.path.isdir(reports) and os.access(reports, os.W_OK):
        with open(os.path.join(reports, f"codemender-{os.path.basename(run)}.md"), "w") as fh:
            fh.write(text)
    print(text)
    return 0


if __name__ == "__main__":
    sys.exit(main())
