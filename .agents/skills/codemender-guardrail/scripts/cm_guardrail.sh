#!/usr/bin/env bash
# CodeMender guardrail driver for the `codemender` specialist.
#
#   cm_guardrail.sh preflight          cm version + ADC/project + cm init (--verify)
#   cm_guardrail.sh scan [path]        cm find -> cm report -f json -> cm_triage.py
#   cm_guardrail.sh fix [FID...]       cm fix -> extract_cm_diff.py -> git apply
#   cm_guardrail.sh all                preflight + scan + fix
#
# Evidence goes to $CM_RUN_DIR (outside the repo). Mirrors the steps of
# .github/workflows/codemender-pipeline.yml so CI and the agent behave alike.
set -uo pipefail

REPO_ROOT="$(git rev-parse --show-toplevel 2>/dev/null || pwd)"
cd "$REPO_ROOT" || exit 2

SCAN_PATH="${SCAN_PATH:-routes}"
CM_FIX_LIMIT="${CM_FIX_LIMIT:-1}"
CM_FOCUS="${CM_FOCUS:-login}"
CM_MODEL="${CM_MODEL:-gemini-4-argon}"          # frontier model for find/fix (server validates the list)
CM_FIND_MODE="${CM_FIND_MODE:-quick}"           # quick | deep   (cm >= 0.23: deep = concurrent per-file audit)
CM_FIND_DURATION="${CM_FIND_DURATION:-25m}"     # wall-clock cap for cm find (cm >= 0.23)
CM_FIX_DURATION="${CM_FIX_DURATION:-20m}"       # wall-clock cap per cm fix (cm >= 0.23)
# cm >= 0.23 runs agent commands in an OS sandbox (exebox) that needs namespaces a container does not grant.
# Inside a Scion agent container the container itself is the isolation boundary, so default to --sandbox=false there.
if [ -z "${CM_SANDBOX:-}" ]; then
  if [ -f /.dockerenv ] || [ -f /run/.containerenv ] || [ -d /scion-volumes ]; then CM_SANDBOX=false; else CM_SANDBOX=true; fi
fi
CM_RUN_ID="${CM_RUN_ID:-$(date -u +%Y%m%dT%H%M%SZ)}"
if [ -z "${CM_RUN_DIR:-}" ]; then
  if [ -d /scion-volumes/scratchpad ] && [ -w /scion-volumes/scratchpad ]; then
    CM_RUN_DIR="/scion-volumes/scratchpad/codemender/$CM_RUN_ID"
  else
    CM_RUN_DIR="$HOME/.codemender-runs/$CM_RUN_ID"
  fi
fi
mkdir -p "$CM_RUN_DIR"
export CM_RUN_DIR CM_RUN_ID SCAN_PATH

CM_FIX_CONTEXT_DEFAULT="This repository is OWASP Juice Shop on a hardened factory branch. Make the minimal, \
security-correct fix for this finding only. Preserve every '// vuln-code-snippet ...' marker comment exactly \
(start, end, vuln-line, neutral-line, hide-line, hide-start, hide-end) and keep each marker on the equivalent \
line of the fixed code. Keep challenge-tracking calls (challengeUtils.solveIf, verifyPreLoginChallenges, \
verifyPostLoginChallenges) and existing behaviour for legitimate input. Prefer parameterized queries \
(Sequelize replacements or bind parameters) over removing functionality. Do not modify other files."
CM_FIX_CONTEXT="${CM_FIX_CONTEXT:-$CM_FIX_CONTEXT_DEFAULT}"
if [ -n "${CM_FIX_CONTEXT_EXTRA:-}" ]; then
  CM_FIX_CONTEXT="$CM_FIX_CONTEXT $CM_FIX_CONTEXT_EXTRA"
fi

log() { printf '[codemender %s] %s\n' "$(date -u +%H:%M:%S)" "$*"; }

# CodeMender may bill / be enabled on a different project than the one the agent harness uses.
# CM_PROJECT (if set) scopes GOOGLE_CLOUD_PROJECT to cm invocations only.
# CM_GCP_PROJECT is the name the Hub's /usr/local/bin/cm wrapper reads; both are honoured and kept in sync.
CM_EFFECTIVE_PROJECT="${CM_PROJECT:-${CM_GCP_PROJECT:-${GOOGLE_CLOUD_PROJECT:-}}}"
cmx() { GOOGLE_CLOUD_PROJECT="$CM_EFFECTIVE_PROJECT" CM_GCP_PROJECT="$CM_EFFECTIVE_PROJECT" command cm "$@"; }

require_cm() {
  if ! command -v cm >/dev/null 2>&1; then
    if [ -x "$REPO_ROOT/lab/bin/cm-linux" ]; then
      mkdir -p "$HOME/.local/bin"
      install -m 0755 "$REPO_ROOT/lab/bin/cm-linux" "$HOME/.local/bin/cm"
      export PATH="$HOME/.local/bin:$PATH"
      log "installed vendored lab/bin/cm-linux as ~/.local/bin/cm"
    else
      log "ERROR: cm not on PATH and lab/bin/cm-linux missing"; exit 2
    fi
  fi
}

# Feature detection keeps the driver working with both the vendored cm 0.2.0 and cm >= 0.23.
cm_caps() {
  [ -n "${CM_CAPS_DONE:-}" ] && return 0
  CM_HELP_ROOT="$(command cm --help 2>&1)"; CM_HELP_FIND="$(command cm find --help 2>&1)"; CM_HELP_FIX="$(command cm fix --help 2>&1)"
  CM_CAPS_DONE=1
}
has() { grep -q -- "$2" <<<"$1"; }
model_flags() {
  cm_caps
  [ -n "$CM_MODEL" ] || return 0
  printf '%s\n' --model "$CM_MODEL"
  if has "$CM_HELP_ROOT" '--force-model'; then printf '%s\n' --force-model; fi
}
sandbox_flags() {
  cm_caps
  if [ "$CM_SANDBOX" = false ] && has "$CM_HELP_ROOT" '--sandbox'; then printf '%s\n' --sandbox=false; fi
}
find_flags() {
  cm_caps; model_flags; sandbox_flags
  if [ "$CM_FIND_MODE" = quick ] && has "$CM_HELP_FIND" '--quick'; then printf '%s\n' --quick; fi
  if [ "$CM_FIND_MODE" = deep ] && has "$CM_HELP_FIND" '--deep'; then printf '%s\n' --deep; fi
  if has "$CM_HELP_FIND" '--duration'; then printf '%s\n' --duration "$CM_FIND_DURATION"; fi
}
fix_flags() {
  cm_caps; model_flags; sandbox_flags
  # --no-reset: never let cm reset the agent's working tree (it is already a clean branch off factory/main).
  if has "$CM_HELP_FIX" '--no-reset'; then printf '%s\n' --no-reset; fi
  if has "$CM_HELP_FIX" '--duration'; then printf '%s\n' --duration "$CM_FIX_DURATION"; fi
}

cmd_preflight() {
  require_cm
  cm_caps
  local out="$CM_RUN_DIR/preflight.log"
  {
    echo "run_id=$CM_RUN_ID"
    echo "repo=$(git config --get remote.origin.url 2>/dev/null | sed -E 's#https://[^@]+@#https://#')"
    echo "branch=$(git rev-parse --abbrev-ref HEAD) head=$(git rev-parse --short HEAD)"
    echo "cm=$(cmx --version 2>&1 | head -1)"
    echo "GOOGLE_CLOUD_PROJECT=${GOOGLE_CLOUD_PROJECT:-<unset>} cm_project=${CM_EFFECTIVE_PROJECT:-<unset>}"
    if [ -n "${GOOGLE_APPLICATION_CREDENTIALS:-}" ]; then echo "adc=GOOGLE_APPLICATION_CREDENTIALS file"
    elif curl -s -m 2 -H 'Metadata-Flavor: Google' http://metadata.google.internal/computeMetadata/v1/instance/service-accounts/default/email >/dev/null 2>&1; then
      echo "adc=gce-metadata ($(curl -s -m 2 -H 'Metadata-Flavor: Google' http://metadata.google.internal/computeMetadata/v1/instance/service-accounts/default/email))"
    else echo "adc=gcloud user ADC (or none)"; fi
    echo "----- cm init -----"
    cmx init -y 2>&1 || true
    echo "----- cm init --verify -----"
    cmx init --verify 2>&1
    echo "verify_exit=$?"
    if has "$CM_HELP_ROOT" 'health'; then
      echo "----- cm health -----"
      cmx health 2>&1
      echo "health_exit=$?"
    fi
    echo "model=$CM_MODEL find_mode=$CM_FIND_MODE sandbox=$CM_SANDBOX"
  } 2>&1 | tee "$out"
  if [ -z "$CM_EFFECTIVE_PROJECT" ]; then
    log "ERROR: neither CM_PROJECT nor GOOGLE_CLOUD_PROJECT is set"; return 2
  fi
  if grep -qiE 'activate|no codemender agent|agent not found' "$out"; then
    log "ACTION NEEDED: one-time CodeMender activation for project $CM_EFFECTIVE_PROJECT:"
    log "https://console.cloud.google.com/agent-platform/agents/codemender/activate?location=global&project=$CM_EFFECTIVE_PROJECT"
    return 3
  fi
  grep -q '^verify_exit=0' "$out" || log "WARNING: cm init --verify reported problems (see $out)"
  return 0
}

cmd_scan() {
  require_cm
  local path="${1:-$SCAN_PATH}"
  local t0=$SECONDS
  cm_caps
  mapfile -t FF < <(find_flags)
  # --bypass-warning: cm >= 0.23's server agent calls run_command during find too; without the acknowledgement
  # cm refuses the tool call in a non-interactive shell and the scan exits 2 (see issue #6).
  log "cm find $path -y --bypass-warning ${FF[*]} (uploads $path to CodeMender; several minutes is normal)"
  cmx --bypass-warning find "$path" -y "${FF[@]}" 2>&1 | tee "$CM_RUN_DIR/find.cm.log"
  local find_rc=${PIPESTATUS[0]}
  log "cm find finished in $((SECONDS - t0))s (exit $find_rc)"
  if grep -qiE 'must be coordinated|allowlist' "$CM_RUN_DIR/find.cm.log"; then
    log "ACTION NEEDED: project ${CM_EFFECTIVE_PROJECT:-?} is not enabled for the CodeMender preview (StartSession refused)."
    log "Ask the PO to complete CodeMender onboarding/activation for this project, then re-run scan."
  fi
  cmx report -f json > "$CM_RUN_DIR/cm-security-report.json" 2> "$CM_RUN_DIR/cm-report.err" || true
  : > "$CM_RUN_DIR/triage.outputs"; : > "$CM_RUN_DIR/triage.md"
  GITHUB_OUTPUT="$CM_RUN_DIR/triage.outputs" GITHUB_STEP_SUMMARY="$CM_RUN_DIR/triage.md" CM_FIX_LIMIT=50 \
    python3 .github/scripts/cm_triage.py "$CM_RUN_DIR/cm-security-report.json" | tee "$CM_RUN_DIR/triage.txt"
  python3 - "$CM_RUN_DIR" "$CM_FOCUS" "$CM_FIX_LIMIT" "$((SECONDS - t0))" "$find_rc" <<'PY'
import json, os, re, sys
sys.dont_write_bytecode = True  # keep the repo clean (no .github/scripts/__pycache__)
sys.path.insert(0, ".github/scripts")
import cm_triage as t
run, focus, limit, secs, find_rc = sys.argv[1], sys.argv[2], int(sys.argv[3]), int(sys.argv[4]), int(sys.argv[5])
raw = open(os.path.join(run, "cm-security-report.json"), encoding="utf-8", errors="replace").read()
findings = t.extract_findings(raw)
# Fail closed: a scan that errored, or a report that is missing / null / not JSON, is no evidence of safety.
report_ok = False
try:
    report_ok = isinstance(json.loads(raw.strip() or "null"), (list, dict))
except ValueError:
    report_ok = bool(findings)
def g(f, *k): return str(t._get(f, *k, default=""))
def conf(f):
    try: return int(t._get(f, "Confidence", "confidence", default=0) or 0)
    except (TypeError, ValueError): return 0
blocking = [f for f in findings if t.severity_of(f) in t.BLOCKING]
ROOT = os.getcwd()
def rel(p):  # cm >= 0.23 reports absolute paths; keep evidence repo-relative
    if p and os.path.isabs(p):
        r = os.path.relpath(p, ROOT)
        return r if not r.startswith("..") else re.sub(r"^.*?/(%s/)" % re.escape(os.environ.get("SCAN_PATH", "routes")), r"\1", p)
    return p
rx = re.compile(focus, re.I) if focus else None
def key(f):
    hit = 1 if rx and (rx.search(g(f, "FilePath", "file_path", "file")) or rx.search(g(f, "Title", "title"))) else 0
    return (hit, t.RANK.get(t.severity_of(f), 0), conf(f))
blocking.sort(key=key, reverse=True)
sel = blocking[:max(1, limit)]
counts = {}
for f in findings:
    counts[t.severity_of(f) or "OTHER"] = counts.get(t.severity_of(f) or "OTHER", 0) + 1
out = {
    "run_id": os.environ.get("CM_RUN_ID"), "scan_path": os.environ.get("SCAN_PATH"), "scan_seconds": secs,
    "total": len(findings), "counts": counts,
    "high_critical": sum(1 for f in findings if t.severity_of(f) in t.BLOCKING),
    "gate": "ERROR" if (find_rc != 0 or not report_ok) else ("BLOCK" if blocking else "PASS"), "focus": focus,
    "find_exit": find_rc, "report_ok": report_ok,
    "findings": [{"id": g(f, "FindingID", "finding_id", "id"), "severity": t.severity_of(f),
                  "title": g(f, "Title", "title"), "file": rel(g(f, "FilePath", "file_path", "file")),
                  "confidence": conf(f)} for f in sorted(findings, key=lambda f: (t.RANK.get(t.severity_of(f), 0), conf(f)), reverse=True)],
    "selected": [g(f, "FindingID", "finding_id", "id") for f in sel if blocking],
}
json.dump(out, open(os.path.join(run, "triage.json"), "w"), indent=2)
open(os.path.join(run, "gate.txt"), "w").write(out["gate"] + "\n")
print(f"gate={out['gate']} total={out['total']} high_critical={out['high_critical']} selected={' '.join(out['selected']) or '(none)'}")
for f in out["findings"][:10]:
    print(f"  {f['severity']:<8} {f['file']:<28} {f['id'][:12]}  {f['title'][:70]}")
if out["gate"] == "ERROR":
    print(f"gate=ERROR: scan did not complete (cm find exit {find_rc}, report_ok={report_ok}) - failing closed: no scan, no deploy.")
    sys.exit(4)
PY
}

# cm fix (>= 0.23) can swap the repo's .git entry for a symlink to its own scratch repo (/tmp/cm_git_*) and append
# "CodeMender enforced ignores" to .gitignore, even with --no-reset. Snapshot both before each fix, restore after,
# and record what changed, so later git commands and verify_fix.sh see the real repository (issue #6 follow-up).
snapshot_repo_state() {  # $1 = finding id
  local snap="$CM_RUN_DIR/.snap-$1"; rm -rf "$snap"; mkdir -p "$snap"
  if [ -L .git ]; then echo symlink > "$snap/git.type"; readlink .git > "$snap/git.link"
  elif [ -f .git ]; then echo file > "$snap/git.type"; cp .git "$snap/git.file"
  else echo dir > "$snap/git.type"; fi
  git rev-parse --absolute-git-dir > "$snap/git.dir"
  [ -f .gitignore ] && cp .gitignore "$snap/gitignore"
  git status --porcelain > "$snap/status.before"
}
restore_repo_state() {  # $1 = finding id; returns 9 if the repository cannot be restored safely
  local snap="$CM_RUN_DIR/.snap-$1" fx="$CM_RUN_DIR/fix-$1.side-effects.txt" t
  : > "$fx"; t="$(cat "$snap/git.type")"
  case "$t" in
    file)
      if [ -L .git ] || [ ! -f .git ] || ! cmp -s .git "$snap/git.file"; then
        echo "restored .git worktree link (cm left: $(ls -ld .git 2>&1 | awk '{print $1, $NF}'))" >> "$fx"
        rm -rf .git && cp "$snap/git.file" .git
      fi ;;
    symlink)
      if [ "$(readlink .git 2>/dev/null)" != "$(cat "$snap/git.link")" ]; then
        echo "restored .git symlink (cm left: $(ls -ld .git 2>&1 | awk '{print $1, $NF}'))" >> "$fx"
        rm -rf .git && ln -s "$(cat "$snap/git.link")" .git
      fi ;;
    dir)
      if [ -L .git ] || [ ! -d .git ]; then
        echo "FATAL: the .git directory was replaced by cm ($(ls -ld .git 2>&1)); not touching it - restore manually" >> "$fx"
        cat "$fx"; return 9
      fi ;;
  esac
  if [ "$(git rev-parse --absolute-git-dir 2>/dev/null)" != "$(cat "$snap/git.dir")" ]; then
    echo "FATAL: git dir is $(git rev-parse --absolute-git-dir 2>&1), expected $(cat "$snap/git.dir")" >> "$fx"
    cat "$fx"; return 9
  fi
  if [ -f "$snap/gitignore" ] && ! cmp -s .gitignore "$snap/gitignore"; then
    diff -u "$snap/gitignore" .gitignore > "$CM_RUN_DIR/fix-$1.gitignore-side-effect.diff"
    cp "$snap/gitignore" .gitignore
    echo "reverted cm's .gitignore edit (fix-$1.gitignore-side-effect.diff)" >> "$fx"
  fi
  git status --porcelain | grep -v -F -x -f "$snap/status.before" | grep -v -E "^.. ${SCAN_PATH}/" \
    | sed 's/^/changed outside scan path (review before staging): /' >> "$fx" || true
  [ -s "$fx" ] && { log "cm side effects for $1:"; sed 's/^/    /' "$fx"; }
  return 0
}

cmd_fix() {
  require_cm
  local ids=("$@")
  if [ ${#ids[@]} -eq 0 ]; then
    [ -f "$CM_RUN_DIR/triage.json" ] || { log "ERROR: no triage.json in $CM_RUN_DIR (run scan first)"; return 2; }
    mapfile -t ids < <(python3 -c 'import json,sys;[print(i) for i in json.load(open(sys.argv[1]))["selected"] if i]' "$CM_RUN_DIR/triage.json")
  fi
  [ ${#ids[@]} -gt 0 ] || { log "no blocking findings selected - nothing to fix"; return 0; }
  printf '%s\n' "$CM_FIX_CONTEXT" > "$CM_RUN_DIR/fix-context.txt"
  local rc=0
  for FID in "${ids[@]}"; do
    local t0=$SECONDS
    mapfile -t XF < <(fix_flags)
    log "cm fix $FID -y --bypass-warning ${XF[*]} (with repo-invariant context)"
    snapshot_repo_state "$FID"
    cmx --bypass-warning fix "$FID" -y "${XF[@]}" -c "$CM_FIX_CONTEXT" 2>&1 | tee "$CM_RUN_DIR/fix-$FID.cm.log" || true
    restore_repo_state "$FID" || { log "ERROR: repository state unsafe after cm fix $FID - stopping"; return 9; }
    python3 .github/scripts/extract_cm_diff.py "$CM_RUN_DIR/fix-$FID.cm.log" > "$CM_RUN_DIR/fix-$FID.patch" || true
    # cm 0.2.0 prints scan-path-relative diffs; cm >= 0.23 may print repo-root-relative ones. Try both.
    if [ -s "$CM_RUN_DIR/fix-$FID.patch" ] && git apply --check -p1 "$CM_RUN_DIR/fix-$FID.patch" 2>/dev/null; then
      git apply -p1 "$CM_RUN_DIR/fix-$FID.patch"
      log "applied extracted patch for $FID ($((SECONDS - t0))s)"
    elif [ -s "$CM_RUN_DIR/fix-$FID.patch" ] && git apply --check -p1 --directory="$SCAN_PATH" "$CM_RUN_DIR/fix-$FID.patch" 2>/dev/null; then
      git apply -p1 --directory="$SCAN_PATH" "$CM_RUN_DIR/fix-$FID.patch"
      log "applied extracted patch for $FID ($((SECONDS - t0))s)"
    elif [ -n "$(git status --porcelain -- "$SCAN_PATH")" ]; then
      log "cm wrote the change directly for $FID ($((SECONDS - t0))s)"
      git diff -- "$SCAN_PATH" > "$CM_RUN_DIR/fix-$FID.patch"
    else
      log "WARNING: no usable diff for $FID"; rc=1
    fi
  done
  git status --porcelain -- "$SCAN_PATH" | tee "$CM_RUN_DIR/fix-status.txt"
  git diff -- "$SCAN_PATH" > "$CM_RUN_DIR/fix-combined.diff"
  return $rc
}

case "${1:-}" in
  preflight) shift; cmd_preflight "$@" ;;
  scan) shift; cmd_scan "$@" ;;
  fix) shift; cmd_fix "$@" ;;
  all) shift; cmd_preflight && cmd_scan && cmd_fix ;;
  *) sed -n '2,10p' "$0"; exit 2 ;;
esac
rc=$?
log "evidence: $CM_RUN_DIR"
exit $rc
