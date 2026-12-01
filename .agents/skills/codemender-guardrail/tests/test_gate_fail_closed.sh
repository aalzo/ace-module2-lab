#!/usr/bin/env bash
# Regression tests for the cm_guardrail.sh security gate, using a fake `cm` (no network, no credentials).
#   bash .agents/skills/codemender-guardrail/tests/test_gate_fail_closed.sh
# The gate must fail closed: any scan that errors or is truncated is gate=ERROR (exit 4), never PASS.
set -uo pipefail
ROOT="$(git rev-parse --show-toplevel)"
DRIVER="$ROOT/.agents/skills/codemender-guardrail/scripts/cm_guardrail.sh"
TMP="$(mktemp -d)"; trap 'rm -rf "$TMP"' EXIT
mkdir -p "$TMP/bin"
fails=0

fake_cm() {  # $1 = find exit code, $2 = find stdout, $3 = report json
  cat > "$TMP/bin/cm" <<FAKE
#!/usr/bin/env bash
args=" \$* "
[[ "\$args" == *" --help "* ]] && { echo "--bypass-warning --force-model --sandbox --quick --duration --no-reset"; exit 0; }
[[ "\$args" == *" --version "* ]] && { echo "cm version 0.23.0"; exit 0; }
if [[ "\$args" == *" find "* ]]; then
  [[ "\$args" == *" --bypass-warning "* ]] || { echo "run_command refused: responsibility warning not acknowledged"; exit 2; }
  printf '%s\n' "$2"; exit $1
fi
[[ "\$args" == *" report "* ]] && { printf '%s\n' '$3'; exit 0; }
exit 0
FAKE
  chmod +x "$TMP/bin/cm"
}

check() {  # name, want_gate, want_rc
  local name="$1" want_gate="$2" want_rc="$3" run="$TMP/run-$1"
  PATH="$TMP/bin:$PATH" CM_RUN_DIR="$run" GOOGLE_CLOUD_PROJECT=test-project CM_SANDBOX=false \
    bash "$DRIVER" scan > "$run.log" 2>&1
  local rc=$? gate; gate="$(cat "$run/gate.txt" 2>/dev/null || echo none)"
  if [ "$gate" = "$want_gate" ] && [ "$rc" = "$want_rc" ]; then
    echo "ok   - $name (gate=$gate rc=$rc)"
  else
    echo "FAIL - $name: want gate=$want_gate rc=$want_rc, got gate=$gate rc=$rc"; sed 's/^/       /' "$run.log" | tail -5; fails=$((fails + 1))
  fi
}

BLOCKING='[{"finding_id":"c5f5fb26","severity":"CRITICAL","title":"SQL Injection in login","file_path":"/workspace/routes/login.ts","confidence":"100%"},{"finding_id":"7f5b2d39","severity":"HIGH","title":"Zip Slip","file_path":"/workspace/routes/fileUpload.ts"}]'

fake_cm 0 "Summary: 1 CRITICAL, 1 HIGH" "$BLOCKING";            check complete-scan-with-findings BLOCK 0
fake_cm 0 "No vulnerabilities found!" "[]";                      check complete-clean-scan PASS 0
fake_cm 50 "No vulnerabilities found!" "[]";                     check truncated-scan-claims-clean ERROR 4
fake_cm 50 "Stopped at --duration limit" "$BLOCKING";            check truncated-scan-with-partial-findings ERROR 4
fake_cm 1 "Error: Access to the CodeMender preview release must be coordinated." "null"; check access-refused ERROR 4
fake_cm 0 "ok" "not json";                                       check malformed-report ERROR 4
fake_cm 0 "ok" "";                                               check empty-report ERROR 4

# The selected finding must prefer the focus file (login) among blocking findings.
fake_cm 0 "Summary" "$BLOCKING"; PATH="$TMP/bin:$PATH" CM_RUN_DIR="$TMP/run-sel" GOOGLE_CLOUD_PROJECT=t bash "$DRIVER" scan >/dev/null 2>&1
sel="$(python3 -c 'import json,sys;print(" ".join(json.load(open(sys.argv[1]))["selected"]))' "$TMP/run-sel/triage.json")"
if [ "$sel" = "c5f5fb26" ]; then echo "ok   - focus selects login finding"; else echo "FAIL - focus selection: got '$sel'"; fails=$((fails + 1)); fi

[ "$fails" -eq 0 ] && echo "PASS (all gate checks)" || { echo "FAILED: $fails"; exit 1; }
