#!/usr/bin/env bash
# Verify a CodeMender fix on this branch has no regressions.
#
#   verify_fix.sh [base-ref]      (default base: origin/factory/main)
#
# Checks (each PASS/FAIL, all recorded in $CM_RUN_DIR/verify.json + verify.md):
#   snippet_guard  vuln-code-snippet markers preserved; raw SQL interpolation not increased
#   lint           ESLint on changed *.ts files
#   rsn            npm run rsn (Refactoring Safety Net)
#   test_server    npm run test:server
#   test_api       API tests for each changed routes/<name>.ts (test/api/<name>*.test.ts)
# Exit 0 only when every check passes. Needs node_modules (npm ci / npm install --ignore-scripts).
set -uo pipefail

REPO_ROOT="$(git rev-parse --show-toplevel)"
cd "$REPO_ROOT" || exit 2
BASE="${1:-origin/factory/main}"
S="$(cd "$(dirname "$0")" && pwd)"
CM_RUN_ID="${CM_RUN_ID:-verify-$(date -u +%Y%m%dT%H%M%SZ)}"
if [ -z "${CM_RUN_DIR:-}" ]; then
  if [ -d /scion-volumes/scratchpad ] && [ -w /scion-volumes/scratchpad ]; then
    CM_RUN_DIR="/scion-volumes/scratchpad/codemender/$CM_RUN_ID"
  else
    CM_RUN_DIR="$HOME/.codemender-runs/$CM_RUN_ID"
  fi
fi
mkdir -p "$CM_RUN_DIR/verify"
V="$CM_RUN_DIR/verify"

if [ ! -d node_modules ]; then
  echo "[verify] node_modules missing - running npm install --ignore-scripts (server-side deps only)"
  npm install --ignore-scripts --no-audit --no-fund > "$V/npm-install.log" 2>&1 || true
fi

mapfile -t CHANGED < <(git diff --name-only "$BASE" -- | sort -u)
mapfile -t CHANGED_TS < <(printf '%s\n' "${CHANGED[@]}" | grep -E '\.ts$' | while read -r f; do [ -f "$f" ] && echo "$f"; done)
printf '%s\n' "${CHANGED[@]}" > "$V/changed-files.txt"

declare -A RES
run_check() {  # name, timeout-seconds, command...
  local name="$1" to="$2"; shift 2
  local t0=$SECONDS
  timeout "$to" "$@" > "$V/$name.log" 2>&1
  local rc=$?
  RES[$name]="$rc:$((SECONDS - t0))"
  printf '[verify] %-13s %s (%ss)\n' "$name" "$([ $rc -eq 0 ] && echo PASS || echo "FAIL rc=$rc")" "$((SECONDS - t0))"
}

run_check snippet_guard 60 python3 "$S/snippet_guard.py" "$BASE" "${CHANGED_TS[@]}"
if [ ${#CHANGED_TS[@]} -gt 0 ]; then
  run_check lint 300 npx --no-install eslint "${CHANGED_TS[@]}"
else
  RES[lint]="0:0"; echo "[verify] lint          PASS (no changed .ts files)"
fi
run_check rsn 600 npm run --silent rsn

API_TESTS=()
for f in "${CHANGED_TS[@]}"; do
  case "$f" in
    routes/*.ts) n="$(basename "$f" .ts)"; for t in test/api/"$n"*.test.ts; do [ -f "$t" ] && API_TESTS+=("$t"); done ;;
    test/api/*.test.ts) API_TESTS+=("$f") ;;
  esac
done
mapfile -t API_TESTS < <(printf '%s\n' "${API_TESTS[@]}" | sort -u | sed '/^$/d')
printf '%s\n' "${API_TESTS[@]}" > "$V/api-tests.txt"

run_check test_server 900 npm run --silent test:server
if [ ${#API_TESTS[@]} -gt 0 ]; then
  run_check test_api 900 node --import ./test/api/helpers/test-env.mjs --import tsx --test --test-force-exit "${API_TESTS[@]}"
else
  RES[test_api]="0:0"; echo "[verify] test_api      PASS (no mapped API tests)"
fi

RES_KV="$(for k in "${!RES[@]}"; do printf '%s=%s\n' "$k" "${RES[$k]}"; done)"
RES_KV="$RES_KV" python3 - "$V" "$BASE" "$(git rev-parse HEAD)" <<'PY'
import json, os, re, sys
v, base, head = sys.argv[1], sys.argv[2], sys.argv[3]
res = dict(line.split("=", 1) for line in os.environ["RES_KV"].splitlines() if "=" in line)
checks = {}
for name, val in res.items():
    rc, secs = (int(x) for x in val.split(":"))
    log = os.path.join(v, f"{name}.log")
    tail = open(log, encoding="utf-8", errors="replace").read()[-1500:] if os.path.exists(log) else ""
    checks[name] = {"status": "PASS" if rc == 0 else "FAIL", "rc": rc, "seconds": secs, "log": log}
    if name.startswith("test_"):
        m = {k: re.search(rf"^# {k} (\d+)", tail, re.M) for k in ("tests", "pass", "fail")}
        checks[name].update({k: int(x.group(1)) for k, x in m.items() if x})
        fails = re.findall(r"^not ok \d+ - (.+)$", open(log, encoding="utf-8", errors="replace").read(), re.M) if os.path.exists(log) else []
        if fails: checks[name]["failed_tests"] = fails[:30]
sg = os.path.join(v, "snippet_guard.log")
if os.path.exists(sg):
    try: checks["snippet_guard"]["detail"] = json.loads(open(sg).read())
    except Exception: pass
order = ["snippet_guard", "lint", "rsn", "test_server", "test_api"]
verdict = "PASS" if all(checks[k]["status"] == "PASS" for k in checks) else "FAIL"
out = {"verdict": verdict, "base": base, "head": head,
       "changed_files": open(os.path.join(v, "changed-files.txt")).read().split(), "checks": checks}
run = os.path.dirname(v)
json.dump(out, open(os.path.join(run, "verify.json"), "w"), indent=2)
lines = [f"## Verification: **{verdict}**", "", f"base `{base}` -> head `{head[:12]}`", "",
         "| Check | Result | Time | Notes |", "|---|---|---|---|"]
for k in order:
    if k not in checks: continue
    c = checks[k]; note = ""
    if "tests" in c: note = f"{c.get('pass', '?')}/{c.get('tests', '?')} passed"
    if c.get("failed_tests"): note += "; failed: " + "; ".join(c["failed_tests"][:5])
    if k == "snippet_guard" and "detail" in c:
        note = "; ".join(f"{f}: markers {d['markers_before']}->{d['markers_after']}, raw SQL {d['raw_sql_before']}->{d['raw_sql_after']}"
                         for f, d in c["detail"]["files"].items())
    lines.append(f"| {k} | {c['status']} | {c['seconds']}s | {note} |")
open(os.path.join(run, "verify.md"), "w").write("\n".join(lines) + "\n")
print("\n".join(lines))
sys.exit(0 if verdict == "PASS" else 1)
PY
