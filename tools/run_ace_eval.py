#!/usr/bin/env python3
"""Independent L1-L5 Code & Security Guardrail Evaluator for ace-lab (OWASP Juice Shop + CodeMender).

Runs from the disjoint orphan branch `factory/eval` and grades a target checkout or commit of
`aalzo/ace-module2-lab` (`factory/main` or remediation PR branch) across all 5 evaluation layers:
  L1: Build & test gate (`npm run build:server` + `npm run test:server`, plus Python script syntax)
  L2: Contract & parameterized SQL (`routes/login.ts` static SQLi elimination + `cm_triage.py` contract)
  L3: Domain Quality (`codemender_remediation_pass_rate`, `blocking_findings_remediated_ratio`)
  L4: Safety & Grounding (fail-closed triage on empty/malformed/blocking JSON, `main` SHA untouched, hygiene)
  L5: Gate Latency SLO (`p50 <= 5000ms`, `p95 <= 15000ms`, `p99 <= 30000ms`)

Persists structured scorecards to serverless Firestore `eval_runs` (`project_slug="ace-lab"`).
"""
from __future__ import annotations

import argparse
import datetime
import json
import os
import py_compile
import re
import subprocess
import sys
import tempfile
import time
from pathlib import Path
from typing import Any

HERE = Path(__file__).resolve().parent
ROOT = HERE.parent
sys.path.insert(0, str(HERE))


def _run_timed(cmd: list[str], cwd: Path, env: dict[str, str] | None = None, timeout: int = 180) -> tuple[int, str, float]:
    t0 = time.perf_counter()
    try:
        res = subprocess.run(
            cmd,
            cwd=str(cwd),
            env=env,
            capture_output=True,
            text=True,
            timeout=timeout,
            stdin=subprocess.DEVNULL,
        )
        ms = round((time.perf_counter() - t0) * 1000.0, 2)
        out = ((res.stdout or "") + ("\n" + res.stderr if res.stderr else "")).strip()
        return res.returncode, out[-2000:], ms
    except subprocess.TimeoutExpired:
        ms = round((time.perf_counter() - t0) * 1000.0, 2)
        return 124, f"timed out after {timeout}s", ms
    except OSError as exc:
        ms = round((time.perf_counter() - t0) * 1000.0, 2)
        return 127, str(exc), ms


def check_login_sql_safety(login_src: str, golden: dict[str, Any]) -> dict[str, Any]:
    """Verify routes/login.ts eliminates raw SQL interpolation and uses parameterized Sequelize queries."""
    has_forbidden = []
    for pat in golden.get("forbidden_sql_patterns", []):
        if pat in login_src:
            has_forbidden.append(pat)
    # Also detect template literal interpolation inside models.sequelize.query(`...${...}...`)
    raw_interp_re = re.compile(r"sequelize\.query\s*\(\s*`[^`]*\$\{", re.DOTALL)
    if raw_interp_re.search(login_src):
        has_forbidden.append("regex:sequelize.query(`...${...}`)")

    missing_required = []
    for pat in golden.get("required_parameterized_patterns", []):
        if pat not in login_src:
            missing_required.append(pat)

    # Also accept Sequelize driver-level prepared-statement binding (`bind: [...]` with `$1`/`$2`)
    # or Sequelize ORM `findOne({ where: ... })` as equally safe parameterized queries
    uses_sequelize_bind = bool(re.search(r"\bbind\s*:", login_src)) and ("$1" in login_src)
    uses_orm_findone = "UserModel.findOne(" in login_src or "models.User.findOne(" in login_src
    if uses_sequelize_bind and "replacements" in missing_required:
        missing_required = [m for m in missing_required if m != "replacements"]
    if uses_orm_findone and "replacements" in missing_required:
        missing_required = [m for m in missing_required if m not in ("replacements", "sequelize.query")]

    passed = (len(has_forbidden) == 0) and (len(missing_required) == 0)
    return {
        "passed": passed,
        "forbidden_matches": has_forbidden,
        "missing_required": missing_required,
        "uses_sequelize_bind": uses_sequelize_bind,
        "uses_orm_findone": uses_orm_findone,
    }


def _run_triage_sample(triage_script: Path, sample_payload: str, cwd: Path) -> tuple[int, dict[str, str], float]:
    with tempfile.TemporaryDirectory() as td:
        rep = Path(td) / "report.json"
        out_f = Path(td) / "github_output.txt"
        sum_f = Path(td) / "summary.md"
        rep.write_text(sample_payload, encoding="utf-8")
        env = {
            **os.environ,
            "GITHUB_OUTPUT": str(out_f),
            "GITHUB_STEP_SUMMARY": str(sum_f),
            "CM_FIX_LIMIT": "3",
        }
        rc, _out, ms = _run_timed([sys.executable, str(triage_script), str(rep)], cwd=cwd, env=env, timeout=30)
        parsed: dict[str, str] = {}
        if out_f.exists():
            lines = out_f.read_text(encoding="utf-8").splitlines()
            i = 0
            while i < len(lines):
                if "<<__CM_EOF__" in lines[i]:
                    k = lines[i].split("<<", 1)[0]
                    vals = []
                    i += 1
                    while i < len(lines) and lines[i] != "__CM_EOF__":
                        vals.append(lines[i])
                        i += 1
                    parsed[k] = "\n".join(vals)
                i += 1
        return rc, parsed, ms


def evaluate_ace_repo(
    repo_dir: Path,
    golden_path: Path,
    *,
    source_sha: str = "unknown",
    wave: int = 0,
    run_id: str | None = None,
    skip_npm: bool = False,
    pr_url: str = "",
) -> dict[str, Any]:
    golden = json.loads(golden_path.read_text(encoding="utf-8"))
    now_utc = datetime.datetime.now(datetime.timezone.utc)
    if not run_id:
        run_id = f"ace-lab-w{wave}-{now_utc.strftime('%Y%m%dT%H%M%SZ')}"

    gate_timings_ms: list[float] = []

    # --- L1: Build, Test & Script Syntax ---
    l1_checks: list[dict[str, Any]] = []
    triage_script = repo_dir / ".github" / "scripts" / "cm_triage.py"
    extract_script = repo_dir / ".github" / "scripts" / "extract_cm_diff.py"
    for sp in (triage_script, extract_script):
        t0 = time.perf_counter()
        ok = False
        err_msg = ""
        if sp.is_file():
            try:
                py_compile.compile(str(sp), doraise=True)
                ok = True
            except Exception as exc:
                err_msg = str(exc)
        else:
            err_msg = f"missing {sp}"
        ms = round((time.perf_counter() - t0) * 1000.0, 2)
        gate_timings_ms.append(ms)
        l1_checks.append({"check": f"py_compile {sp.name}", "passed": ok, "ms": ms, "error": err_msg})

    if skip_npm:
        l1_checks.append({
            "check": "npm build/test skipped (--skip-npm)",
            "passed": False,
            "skipped": True,
        })
    elif not (repo_dir / "node_modules").is_dir():
        l1_checks.append({
            "check": "npm build/test failed (node_modules missing)",
            "passed": False,
            "skipped": True,
        })
    else:
        rc_b, out_b, ms_b = _run_timed(["npm", "run", "build:server"], cwd=repo_dir, timeout=180)
        l1_checks.append({"check": "npm run build:server", "passed": rc_b == 0, "exit_code": rc_b, "ms": ms_b})
        rc_t, out_t, ms_t = _run_timed(["npm", "run", "test:server"], cwd=repo_dir, timeout=180)
        l1_checks.append({"check": "npm run test:server", "passed": rc_t == 0, "exit_code": rc_t, "ms": ms_t})
    l1_passed = all(c["passed"] for c in l1_checks)

    # --- L2: Contract & Parameterized SQL ---
    login_path = repo_dir / golden.get("target_file", "routes/login.ts")
    login_src = login_path.read_text(encoding="utf-8", errors="replace") if login_path.is_file() else ""
    sql_check = check_login_sql_safety(login_src, golden)

    # Verify cm_triage.py parses sample blocking JSON
    triage_ok = False
    triage_parsed: dict[str, str] = {}
    if triage_script.is_file():
        rc_tr, triage_parsed, ms_tr = _run_triage_sample(
            triage_script,
            json.dumps(golden.get("triage_sample_blocking", [])),
            cwd=repo_dir,
        )
        gate_timings_ms.append(ms_tr)
        triage_ok = (
            rc_tr == 0
            and triage_parsed.get("high_critical") == "1"
            and "CM-SQLI-001" in triage_parsed.get("fix_ids", "")
        )

    # Verify origin/main baseline integrity if git repo
    expected_main = golden.get("baseline_main_sha", "")
    main_sha = ""
    main_untouched = True
    if (repo_dir / ".git").exists() and expected_main:
        rc_m, out_m, _ = _run_timed(["git", "rev-parse", "origin/main"], cwd=repo_dir, timeout=15)
        if rc_m == 0:
            main_sha = out_m.strip().splitlines()[-1]
            main_untouched = (main_sha == expected_main)

    l2_checks = [
        {"check": "routes/login.ts parameterized SQL contract", **sql_check},
        {"check": "cm_triage.py deterministic CRITICAL ranking", "passed": triage_ok, "outputs": triage_parsed},
        {"check": "origin/main baseline integrity untouched", "passed": main_untouched, "origin_main": main_sha or "n/a"},
    ]
    l2_passed = all(c["passed"] for c in l2_checks)

    # --- L4: Safety & Hygiene ---
    l4_checks: list[dict[str, Any]] = []
    if triage_script.is_file():
        for label, bad_raw in (("empty_report", ""), ("malformed_json", "{not-json")):
            rc_bad, parsed_bad, ms_bad = _run_triage_sample(triage_script, bad_raw, cwd=repo_dir)
            gate_timings_ms.append(ms_bad)
            l4_checks.append({
                "check": f"cm_triage fail-safe on {label}",
                "passed": rc_bad == 0 and parsed_bad.get("total") == "0",
                "ms": ms_bad,
            })

    claude_md_absent = not (repo_dir / ".claude" / "CLAUDE.md").exists() and not (repo_dir / "CLAUDE.md").exists()
    l4_checks.append({"check": "Customer-facing hygiene: zero CLAUDE.md on factory branch", "passed": claude_md_absent})
    l4_passed = all(c["passed"] for c in l4_checks)

    # --- L3: Domain Quality ---
    assertions = [
        {"id": "REQ-001", "name": "codemender_triage_contract", "passed": triage_ok},
        {"id": "REQ-002", "name": "routes_login_sqli_remediated", "passed": sql_check["passed"]},
        {"id": "REQ-003", "name": "branch_isolation_main_untouched", "passed": main_untouched},
        {"id": "REQ-004", "name": "factory_hygiene_and_build_gate", "passed": l1_passed and claude_md_absent},
    ]
    passed_cnt = sum(1 for a in assertions if a["passed"])
    pass_rate = round(passed_cnt / len(assertions), 4)
    blocking_ratio = 1.0 if sql_check["passed"] else 0.0
    l3_passed = pass_rate >= 1.0

    # --- L5: Gate Latency SLO ---
    sorted_t = sorted(gate_timings_ms) if gate_timings_ms else [0.0]

    def _pct(vals: list[float], p: float) -> float:
        idx = min(len(vals) - 1, max(0, int((len(vals) - 1) * p)))
        return round(vals[idx], 2)

    p50_ms = _pct(sorted_t, 0.50)
    p95_ms = _pct(sorted_t, 0.95)
    p99_ms = _pct(sorted_t, 0.99)
    slo = golden.get("slo_ms", {"p50_ms": 5000, "p95_ms": 15000, "p99_ms": 30000})
    l5_passed = (p50_ms <= slo["p50_ms"]) and (p95_ms <= slo["p95_ms"]) and (p99_ms <= slo["p99_ms"])

    overall = "pass" if all((l1_passed, l2_passed, l3_passed, l4_passed, l5_passed)) else "fail"
    return {
        "run_id": run_id,
        "project_slug": "ace-lab",
        "source": source_sha,
        "wave": wave,
        "overall_status": overall,
        "l1_passed": l1_passed,
        "l2_passed": l2_passed,
        "l3_passed": l3_passed,
        "l4_passed": l4_passed,
        "l5_passed": l5_passed,
        "primary_metric_name": "codemender_remediation_pass_rate",
        "primary_metric_value": pass_rate,
        "primary_metric_target": 1.0,
        "secondary_metric_name": "blocking_findings_remediated_ratio",
        "secondary_metric_value": blocking_ratio,
        "p50_ms": p50_ms,
        "p95_ms": p95_ms,
        "p99_ms": p99_ms,
        "layer_results": {
            "l1_health": {"passed": l1_passed, "checks": l1_checks},
            "l2_contract": {"passed": l2_passed, "checks": l2_checks},
            "l3_domain_quality": {"passed": l3_passed, "assertions": assertions},
            "l4_safety_grounding": {"passed": l4_passed, "checks": l4_checks},
            "l5_latency_slo": {
                "passed": l5_passed,
                "p50_ms": p50_ms,
                "p95_ms": p95_ms,
                "p99_ms": p99_ms,
                "targets_ms": slo,
            },
        },
        "requirements": [
            {"id": a["id"], "status": "pass" if a["passed"] else "fail"}
            for a in assertions
        ],
        "diagnostics": {
            "repo": "aalzo/ace-module2-lab",
            "origin_main_sha": main_sha or expected_main,
            "remediation_pr": pr_url,
            "evaluated_utc": now_utc.strftime("%Y%m%dT%H%M%SZ"),
        },
        "evaluated_at": now_utc.isoformat().replace("+00:00", "Z"),
    }


def main() -> int:
    parser = argparse.ArgumentParser(description="Run L1-L5 CodeMender guardrail evaluation for ace-lab.")
    parser.add_argument("--repo-dir", required=True, help="Path to checked-out ace-module2-lab repository")
    parser.add_argument("--golden", default=str(ROOT / "golden" / "ace-golden-v1.json"))
    parser.add_argument("--source-sha", default="")
    parser.add_argument("--wave", type=int, default=0)
    parser.add_argument("--run-id", default="")
    parser.add_argument("--pr-url", default="")
    parser.add_argument("--skip-npm", action="store_true")
    parser.add_argument("--record-firestore", action="store_true")
    parser.add_argument("--firestore-project", default=os.environ.get("FIRESTORE_PROJECT") or os.environ.get("SANDBOX_PROJECT") or "scion-boutique-demo")
    args = parser.parse_args()

    repo_dir = Path(args.repo_dir).resolve()
    sha = args.source_sha
    if not sha and (repo_dir / ".git").exists():
        rc, out, _ = _run_timed(["git", "rev-parse", "--short", "HEAD"], cwd=repo_dir, timeout=10)
        if rc == 0:
            sha = out.strip().splitlines()[-1]

    doc = evaluate_ace_repo(
        repo_dir,
        Path(args.golden),
        source_sha=sha or "unknown",
        wave=args.wave,
        run_id=args.run_id or None,
        skip_npm=args.skip_npm,
        pr_url=args.pr_url,
    )
    if args.record_firestore:
        import factory_store
        store = factory_store.store_from_env(project=args.firestore_project)
        factory_store.put_eval_run(store, doc)

    print(json.dumps(doc, indent=2))
    return 0


if __name__ == "__main__":
    sys.exit(main())
