# Requirements

Mission: Demonstrate how a Google CodeMender specialist agent joins an autonomous Scion engineering team on OWASP Juice Shop (factory/main), scans routes/ for HIGH/CRITICAL vulnerabilities, auto-remediates SQL injection via cm fix, passes cross-family review, and opens verified remediation PRs while recording security scorecards in the multi-project Observatory.

Non-goals:

- Modifying the student template branch main, branch codemender/auto-remediation, or pre-existing PR #1
- Deploying OWASP Juice Shop to public internet endpoints or Cloud Run production traffic
- Provisioning relational databases such as Cloud Spanner, Cloud SQL, or AlloyDB

Each requirement has a stable ID. Never renumber an ID; mark it `Withdrawn` instead.

## REQ-001: Autonomous CodeMender scan and fail-closed triage on routes/

Run cm init, cm find routes -y, cm report -f json, and .github/scripts/cm_triage.py against the Juice Shop routes/ directory to identify and rank HIGH/CRITICAL vulnerabilities and block release whenever blocking findings remain or scanning fails.

### Acceptance criteria

- [ ] cm report -f json produces parseable findings and .github/scripts/cm_triage.py outputs deterministic total, high_critical, and fix_ids counts
- [ ] Security gate fails closed (non-zero exit) when high_critical > 0 or scan output is missing

### Work items

- Wave 1.1: Run CodeMender security guardrail on routes/, remediate CRITICAL SQL injection in routes/login.ts, and open verified PR to factory/main
- Wave 2.1: Remediate next ranked HIGH finding in routes/ via CodeMender and record post-wave ace-lab scorecard

## REQ-002: Autonomous SQL injection remediation in routes/login.ts via cm fix

Apply CodeMender remediation (cm fix <FID> -y --bypass-warning and .github/scripts/extract_cm_diff.py) to eliminate CRITICAL SQL injection in routes/login.ts using parameterized Sequelize query replacements without breaking legitimate authentication.

### Acceptance criteria

- [ ] routes/login.ts contains zero raw template-literal or string-concatenated SQL interpolation for email/password credentials and uses bound Sequelize replacements
- [ ] npm run build:server and npm run test:server exit 0 after applying the remediation patch

### Work items

- Wave 1.1: Run CodeMender security guardrail on routes/, remediate CRITICAL SQL injection in routes/login.ts, and open verified PR to factory/main
- Wave 1.2: Add server regression unit test verifying parameterized login query rejects SQLi payloads

## REQ-003: Cross-family review and isolated remediation PR targeting factory/main

Land every CodeMender remediation on a fresh branch factory/cm-fix-<issue> targeting factory/main with cross-family Gemini 4 review approval, while keeping main, codemender/auto-remediation, and pre-existing PR #1 completely untouched.

### Acceptance criteria

- [ ] A new GitHub PR from factory/cm-fix-<issue> into factory/main contains the routes/ patch, cm triage evidence, and a cross-family reviewer PASS verdict
- [ ] git rev-parse origin/main remains strictly identical to baseline 528d8223becbb5dd8ac5d0ecea56d3aa93538728 and PR #1 is untouched

### Work items

- Wave 1.1: Run CodeMender security guardrail on routes/, remediate CRITICAL SQL injection in routes/login.ts, and open verified PR to factory/main
- Wave 1.2: Add server regression unit test verifying parameterized login query rejects SQLi payloads
- Wave 2.1: Remediate next ranked HIGH finding in routes/ via CodeMender and record post-wave ace-lab scorecard

## REQ-004: Independent security evaluation scorecard in multi-project Observatory

Execute L1-L5 code and security guardrail checks from the disjoint orphan branch factory/eval and persist structured eval_runs documents under project_slug ace-lab in serverless Firestore for unified visibility in the Observatory Dashboard.

### Acceptance criteria

- [ ] eval-workspace/tools/run_ace_eval.py executes L1-L5 checks and records eval_runs document with project_slug="ace-lab" in Firestore
- [ ] Multi-project Observatory Dashboard renders ace-lab agents (including codemender) and ace-lab security guardrail runs alongside boutique

### Work items

- Wave 2.1: Remediate next ranked HIGH finding in routes/ via CodeMender and record post-wave ace-lab scorecard
