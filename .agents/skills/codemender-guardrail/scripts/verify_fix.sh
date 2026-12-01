#!/usr/bin/env bash
# Verify a CodeMender fix on this branch has no regressions.
#
#   verify_fix.sh [base-ref]      (default base: origin/factory/main)
#
# Checks (each PASS/FAIL, all recorded in $CM_RUN_DIR/verify.json + verify.md):
#   snippet_guard  vuln-code-snippet markers preserved; raw SQL interpolation not increased
#   lint           ESLint on changed *.ts files
#   rsn            npm run rsn (Refactoring Safety Net)
#   test_server    server unit tests (same as npm run test:server)
#   test_api       API tests for each changed routes/<name>.ts (test/api/<name>*.test.ts)
#   Test checks fail only on failures that are new versus the base ref; pre-existing failures are listed.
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
declare -A RES

mapfile -t CHANGED < <(git diff --name-only "$BASE" -- | sort -u | sed '/^$/d')
mapfile -t CHANGED_TS < <(printf '%s\n' "${CHANGED[@]}" | grep -E '\.ts$' | while read -r f; do [ -f "$f" ] && echo "$f"; done)
printf '%s\n' "${CHANGED[@]}" > "$V/changed-files.txt"

# Fail closed on a vacuous run: no diff against the base (or .git hijacked by a tool) proves nothing about a fix.
fail_early() {
  echo "[verify] FAIL: $1"
  python3 -c 'import json,sys,os; run=os.path.dirname(sys.argv[1]); json.dump({"verdict":"FAIL","reason":sys.argv[2],"base":sys.argv[3],"checks":{}},open(os.path.join(run,"verify.json"),"w"),indent=2); open(os.path.join(run,"verify.md"),"w").write("## Verification: **FAIL**\n\n"+sys.argv[2]+"\n")' "$V" "$1" "$BASE"
  exit 1
}
if [ -L .git ] || git rev-parse --absolute-git-dir 2>/dev/null | grep -q '^/tmp/cm_git'; then
  fail_early ".git points at a tool scratch repository ($(ls -ld .git | awk '{print $NF}')) - restore the real .git first"
fi
if [ ${#CHANGED[@]} -eq 0 ] && [ "${VERIFY_ALLOW_EMPTY:-0}" != 1 ]; then
  fail_early "no changes versus $BASE - nothing to verify (set VERIFY_ALLOW_EMPTY=1 for a baseline run)"
fi

if [ ! -d node_modules ]; then
  echo "[verify] node_modules missing - running npm install --ignore-scripts (server-side deps only)"
  npm install --ignore-scripts --no-audit --no-fund > "$V/npm-install.log" 2>&1 || true
fi
if [ ! -f node_modules/sqlite3/build/Release/node_sqlite3.node ]; then
  echo "[verify] sqlite3 native binding missing - running npm rebuild sqlite3"
  npm rebuild sqlite3 --no-audit --no-fund > "$V/npm-rebuild-sqlite3.log" 2>&1 || true
fi
# API tests boot the app, whose startup preconditions require build/server.js and frontend/dist (one-time, a few minutes).
if [ ! -f frontend/dist/frontend/index.html ]; then
  echo "[verify] frontend/dist missing - building the frontend once (API-test precondition)"
  { (cd frontend && npm install --no-audit --no-fund) && npm run build:frontend; } > "$V/build-frontend.log" 2>&1 || true
fi
if [ ! -f build/server.js ]; then
  echo "[verify] build/server.js missing - running npm run build:server"
  npm run --silent build:server > "$V/build-server.log" 2>&1 || true
fi

BASE_TREE=""
cleanup() { [ -n "$BASE_TREE" ] && git worktree remove --force "$BASE_TREE" >/dev/null 2>&1; true; }
trap cleanup EXIT
ensure_base_tree() {
  [ -n "$BASE_TREE" ] && return 0
  BASE_TREE="$(mktemp -d)/base"
  git worktree add -q --detach "$BASE_TREE" "$BASE" || return 1
  ln -s "$REPO_ROOT/node_modules" "$BASE_TREE/node_modules"
  [ -d "$REPO_ROOT/build" ] && ln -s "$REPO_ROOT/build" "$BASE_TREE/build"
  [ -d "$REPO_ROOT/frontend/dist" ] && ln -s "$REPO_ROOT/frontend/dist" "$BASE_TREE/frontend/dist"
  return 0
}
failed_names() {  # tap file -> sorted unique failed test names
  [ -f "$1" ] || return 0
  grep -E '^[[:space:]]*not ok [0-9]+ - ' "$1" | sed -E 's/^[[:space:]]*not ok [0-9]+ - //; s/ # .*$//' | sort -u
}
# node_tests <name> <helper-env.mjs> <test files or globs...>
# FAIL only on failures that do not also fail on the base ref (pre-existing env-specific failures are reported, not blocking).
node_tests() {
  local name="$1" helper="$2"; shift 2
  local t0=$SECONDS
  timeout 900 node --import "$helper" --import tsx --test --test-force-exit \
    --test-reporter=spec --test-reporter-destination=stdout \
    --test-reporter=tap --test-reporter-destination="$V/$name.tap" "$@" > "$V/$name.log" 2>&1
  local rc=$?
  failed_names "$V/$name.tap" > "$V/$name.failed.txt"
  : > "$V/$name.base-failed.txt"; : > "$V/$name.new-failed.txt"
  if [ $rc -ne 0 ] && [ -s "$V/$name.failed.txt" ]; then
    local f base_files=()
    for f in "$@"; do case "$f" in *'*'*) base_files+=("$f") ;; *) git cat-file -e "$BASE:$f" 2>/dev/null && base_files+=("$f") ;; esac; done
    if [ ${#base_files[@]} -gt 0 ] && ensure_base_tree; then
      (cd "$BASE_TREE" && timeout 900 node --import "$helper" --import tsx --test --test-force-exit \
        --test-reporter=tap --test-reporter-destination="$V/$name.base.tap" "${base_files[@]}" > "$V/$name.base.log" 2>&1)
      failed_names "$V/$name.base.tap" > "$V/$name.base-failed.txt"
    fi
    comm -23 "$V/$name.failed.txt" "$V/$name.base-failed.txt" > "$V/$name.new-failed.txt"
    [ -s "$V/$name.new-failed.txt" ] || rc=0
  fi
  RES[$name]="$rc:$((SECONDS - t0))"
  printf '[verify] %-13s %s (%ss)%s\n' "$name" "$([ $rc -eq 0 ] && echo PASS || echo "FAIL rc=$rc")" "$((SECONDS - t0))" \
    "$([ -s "$V/$name.base-failed.txt" ] && echo " [pre-existing on base: $(wc -l < "$V/$name.base-failed.txt")]")"
}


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

node_tests test_server ./test/server/helpers/test-env.mjs "test/server/**/*.unit.test.ts"
if [ ${#API_TESTS[@]} -gt 0 ]; then
  node_tests test_api ./test/api/helpers/test-env.mjs "${API_TESTS[@]}"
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
        tap = os.path.join(v, f"{name}.tap")
        tt = open(tap, encoding="utf-8", errors="replace").read() if os.path.exists(tap) else ""
        m = {k: re.findall(rf"^# {k} (\d+)", tt, re.M) for k in ("tests", "pass", "fail")}
        checks[name].update({k: int(x[-1]) for k, x in m.items() if x})
        def names(suffix):
            pth = os.path.join(v, f"{name}.{suffix}.txt")
            return [l for l in open(pth).read().splitlines() if l.strip()] if os.path.exists(pth) else []
        for key, suffix in (("failed_tests", "failed"), ("preexisting_failures", "base-failed"), ("new_failures", "new-failed")):
            if names(suffix): checks[name][key] = names(suffix)[:30]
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
    if c.get("new_failures"): note += "; NEW failures: " + "; ".join(c["new_failures"][:5])
    elif c.get("failed_tests") and c["status"] == "FAIL": note += "; failed: " + "; ".join(c["failed_tests"][:5])
    if c.get("preexisting_failures"): note += "; pre-existing on base (not blocking): " + "; ".join(c["preexisting_failures"][:3])
    if k == "snippet_guard" and "detail" in c:
        note = "; ".join(f"{f}: markers {d['markers_before']}->{d['markers_after']}, raw SQL {d['raw_sql_before']}->{d['raw_sql_after']}"
                         for f, d in c["detail"]["files"].items())
    lines.append(f"| {k} | {c['status']} | {c['seconds']}s | {note} |")
open(os.path.join(run, "verify.md"), "w").write("\n".join(lines) + "\n")
print("\n".join(lines))
sys.exit(0 if verdict == "PASS" else 1)
PY
