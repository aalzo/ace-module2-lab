# Factory branch rules (`factory/main`)

This branch is the software-factory build trunk for the CodeMender guardrail
demo. The `main` branch is the student lab template and keeps its intentional
vulnerabilities; never push to it, rebase it, or open pull requests against it.

## Branches

| Branch | Owner | Purpose |
|---|---|---|
| `main` | lab instructors | Pristine student template (intentionally vulnerable). Read-only for the factory. |
| `factory/main` | factory `lead` | Build trunk the team hardens. All remediation PRs target it. |
| `factory/cm-fix-<issue-or-run>` | `codemender` | One CodeMender remediation per branch, merged by PR after cross-family review. |
| `factory/eval` | eval team | Orphan branch with the independent evaluation runner (never merged). |
| `codemender/auto-remediation` | lab CI | Created by the lab's GitHub Actions run. Do not modify, merge, close or reuse it or PR #1. |

## Working rules

- Read the root `AGENTS.md` first; it is the project's authoritative guide. Shared
  project skills live in `.ai/skills/`; factory skills live in `.agents/skills/`.
- Security findings in `routes/` are remediated by the `codemender` specialist with
  the `codemender-guardrail` skill (`.agents/skills/codemender-guardrail/SKILL.md`).
  Other roles hand security gate failures to the lead, who brings `codemender` in.
- Keep every `// vuln-code-snippet ...` marker. Run `npm run rsn` whenever code in
  a snippet block changes, and follow `.ai/skills/verify-rsn-fix/SKILL.md`.
- A remediation is done only when `verify_fix.sh` reports PASS, a reviewer from a
  different model family than the author returns PASS, and the PR against
  `factory/main` is open with the decision summary as its body.
- Never print, echo, log or commit credentials or tokens. CodeMender uses
  Application Default Credentials with `GOOGLE_CLOUD_PROJECT`.
- The GitHub Actions guardrail (`.github/workflows/codemender-pipeline.yml`) only
  runs on pushes to `main`; factory branches are gated by the team instead.
- Commits are signed off (`git commit -s`).
