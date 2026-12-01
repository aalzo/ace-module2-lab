# Invariants

Every change MUST keep these rules. The reviewer checks each one and cites the rule number in a FAIL verdict.

1. Branch main (528d8223becbb5dd8ac5d0ecea56d3aa93538728), branch codemender/auto-remediation, and pre-existing PR #1 MUST NEVER be modified, merged, closed, or reused; all factory commits and PRs target factory/main only.
2. Every CodeMender remediation diff MUST be scoped to targeted vulnerability paths under routes/ and verified by npm run build:server, npm run test:server, and an independent cross-family reviewer PASS verdict before merge.
3. Security guardrail triage MUST fail closed when cm report JSON is empty, unparseable, or reports unaddressed HIGH/CRITICAL findings.
4. Customer-facing hygiene on factory/main MUST use .agents/ and Antigravity conventions only (no .claude/CLAUDE.md, no raw tokens, no internal codenames).
