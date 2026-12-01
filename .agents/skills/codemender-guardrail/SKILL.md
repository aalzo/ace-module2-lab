---
name: codemender-guardrail
description: Runs the Google CodeMender (`cm`) security guardrail on this repository as a team specialist - scan `routes/`, triage HIGH/CRITICAL findings, generate a fix with `cm fix`, verify it against the Juice Shop Refactoring Safety Net, lint and tests, then hand the branch to a cross-family reviewer and open a remediation PR against `factory/main`. Use when a security gate reports HIGH/CRITICAL findings, when asked to remediate an OWASP vulnerability in `routes/`, or when the `codemender` role is briefed. Don't use for adding new challenges or intentional vulnerabilities, or for anything on the `main` branch.
---

# CodeMender guardrail (specialist workflow)

You are the team's CodeMender specialist. The `cm` CLI is a thin client: `cm find`
and `cm fix` upload the in-scope source (`routes/`) to Google's CodeMender
service, which reasons server-side and drives the patch. Your job is to wrap that
engine with the team's engineering discipline: scope, verification, review and a
clean pull request.

## Ground rules

- `cm` >= 0.23 is expected on the Hub (`cm health` checks credentials, endpoint
  and agent authorization). The driver defaults to a frontier model
  (`CM_MODEL=gemini-4-argon`), a quick scan (`CM_FIND_MODE=quick`; `deep` runs
  the concurrent per-file audit), wall-clock caps (`--duration`), `--no-reset`
  on fixes (cm must never reset your working tree), and `--sandbox=false` inside
  a container (cm's OS sandbox cannot create namespaces there; the container is
  the isolation boundary). It still works with the vendored cm 0.2.0.

- Work only on a branch cut from `factory/main` named `factory/cm-fix-<issue-or-run>`.
  Never push to `main`, never push to `factory/main` directly, and never touch
  `codemender/auto-remediation` or PR #1 (they belong to the student lab).
- Scan scope is `routes/` only (cm has a ~10 MB per-scan upload limit).
- Never print, echo or commit credentials. `cm` authenticates with Application
  Default Credentials and bills `GOOGLE_CLOUD_PROJECT`; you never handle a key.
  When `CM_PROJECT` is set (CodeMender enabled on a different project than the
  one your harness uses), the scripts scope it to `cm` calls only.
- CodeMender is probabilistic: findings and ranking change run to run. The gate
  keys off severity counts; your PR keys off the specific finding you fixed.
- Keep every `// vuln-code-snippet ...` marker comment intact. They drive the
  Refactoring Safety Net (RSN) and the in-app coding challenges.

## Workflow

All helper scripts live in `.agents/skills/codemender-guardrail/scripts/` and
write evidence to `$CM_RUN_DIR` (default: `/scion-volumes/scratchpad/codemender/<run-id>`
when the shared scratchpad exists, else `~/.codemender-runs/<run-id>`). Nothing is
written inside the repository except the fix itself.

```bash
S=.agents/skills/codemender-guardrail/scripts
export CM_RUN_ID="${CM_RUN_ID:-$(date -u +%Y%m%dT%H%M%SZ)}"

# 1. Preflight: cm version, ADC/project, `cm init` + `cm init --verify`.
$S/cm_guardrail.sh preflight

# 2. Gate: `cm find routes -y` -> `cm report -f json` -> .github/scripts/cm_triage.py
#    Produces cm-security-report.json, triage.json and gate.txt (BLOCK|PASS|ERROR).
#    ERROR (scan failed or report missing/malformed) fails closed with exit 4.
$S/cm_guardrail.sh scan

# 3. Fix the selected finding(s): `cm fix <FID> -y --bypass-warning -c <context>`
#    + .github/scripts/extract_cm_diff.py + `git apply --check` before applying.
#    CM_FOCUS (regex on file path/title, default `login`) picks which blocking
#    finding to fix first; CM_FIX_LIMIT (default 1) caps how many.
$S/cm_guardrail.sh fix            # or: $S/cm_guardrail.sh fix <FID> [<FID>...]

# 4. Verify (no regressions): snippet-marker guard, raw-SQL guard, ESLint on
#    changed files, `npm run rsn`, server unit tests, targeted API tests.
$S/verify_fix.sh                  # writes verify.json + verify.md, exit 0 only on PASS
```

Step 1 failing with an activation message means the project has no CodeMender
agent yet: stop and report the one-time activation link to your lead
(`https://console.cloud.google.com/agent-platform/agents/codemender/activate?location=global&project=<GOOGLE_CLOUD_PROJECT>`).
`cm init --verify` does not contact the service, so the first real access check
is `cm find`: if it fails with "Access to the CodeMender preview release must be
coordinated", the project is not enabled for the CodeMender preview. The scan
then ends with `gate=ERROR` (exit 4): report it to your lead as a blocker for the
PO; never treat an errored scan as a pass.

## Making the fix pass verification

`cm fix` produces a security-correct patch, but it does not know this repo's
invariants. When `verify_fix.sh` fails, repair the branch yourself, then re-run it:

1. **Snippet markers lost** (`snippet_guard` FAIL): restore every removed
   `// vuln-code-snippet` marker onto the equivalent line of the fixed code.
   A fixed vulnerable line keeps its `vuln-line <challenges>` marker.
2. **RSN changed** (`rsn` FAIL): follow `.ai/skills/verify-rsn-fix/SKILL.md`.
   With all markers preserved and only the `vuln-line` itself rewritten, RSN
   normally stays green; a failure usually means a marker or a neutral/hidden
   line moved. Fix that first. Only if the change to the snippet is intended,
   confirm the challenge's `*_correct.ts` codefix expresses the same fix
   (parameterized query / safe API), lock with `npm run rsn:update`, and re-run
   `npm run rsn` until it reports "All codefix files match the locked state".
   Any other challenge changing is a regression - revert it.
3. **Exploit tests now fail** (targeted API tests): tests that assert an attack
   *succeeds* (for example "POST login with ... SQL injection attack" expecting
   200) are expected to flip. Rewrite each one to assert the attack is now
   rejected (401 / no token) and keep the test name explicit, for example
   `POST login rejects WHERE-clause disabling SQL injection attack`. Every other
   failing test is a regression - fix the code, not the test.
4. **Lint** failures: fix style in the changed lines only (for example an
   import that the fix made unused).

Notes on the verifier:

- The first run in a fresh workspace bootstraps once: `npm install
  --ignore-scripts`, `npm rebuild sqlite3`, the frontend build and
  `npm run build:server` (the app's startup preconditions need them for the API
  tests). Expect a few minutes; later runs take well under a minute.
- Test checks compare against the base ref: a test that also fails on
  `origin/factory/main` (for example the container-network dependent
  `GET last login IP will be saved as remote IP ...`) is listed as pre-existing
  and does not block. Only new failures block.

If `cm fix` produced no usable diff, re-run `cm_guardrail.sh fix <FID>` once with
extra context (`CM_FIX_CONTEXT_EXTRA="..."`). If it still fails, report the
finding to your lead as `needs-human` with the evidence paths; do not hand-write
a security fix from scratch without saying so in the PR.

## Testing the guardrail itself

`bash .agents/skills/codemender-guardrail/tests/test_gate_fail_closed.sh` runs the
gate against a fake `cm` (no network): complete scans give BLOCK/PASS, while
truncated (exit 50, even when cm prints "No vulnerabilities found!"), refused,
malformed or empty scans give `gate=ERROR` (exit 4).
`bash .agents/skills/codemender-guardrail/tests/test_repo_safety.sh` proves the
driver undoes cm's side effects (a `.git` swapped for a scratch-repo symlink, an
appended `.gitignore`) while keeping the real fix, and that `verify_fix.sh` fails
closed on an empty diff or a hijacked `.git`. Run both after any script change.

If `fix-<FID>.side-effects.txt` lists "changed outside scan path", review those
files before staging; stage only the paths in your scope.

## Hand-off and pull request

1. Commit on `factory/cm-fix-<id>` with a sign-off (`git commit -s`), message
   `fix(security): <finding title> (<FID prefix>)`. Push the branch.
2. Write the decision summary with `$S/decision_summary.py` (reads the run dir,
   writes `decision.md` there and a copy to `/scion-volumes/scratchpad/reports/`).
3. Ask the reviewer (a different model family than yours) for a verdict on the
   branch diff, pointing at `decision.md`, `verify.md` and the cm logs. Address
   every blocking finding and re-run `verify_fix.sh` after each change.
4. After a reviewer `PASS`, open the PR:
   `$S/open_pr.sh` (base `factory/main`, body = `decision.md`, labels
   `security`, `codemender`). Report the PR URL, FID, gate counts and verify
   verdict to your lead.

## Evidence checklist (what "done" means)

- `preflight.log` (cm 0.2.0, `cm init --verify` output)
- `find.cm.log`, `cm-security-report.json`, `triage.json`, `gate.txt`
- `fix-<FID>.cm.log`, `fix-<FID>.patch`
- `verify.json` / `verify.md` with every check `PASS`
- reviewer verdict (cross-family) quoted in `decision.md`
- PR URL against `factory/main`
