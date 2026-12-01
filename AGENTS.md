# ACE Module 2 Evaluation Workspace (`factory/eval`)

This disjoint orphan branch hosts the independent L1–L5 CodeMender security guardrail evaluation suite (`tools/run_ace_eval.py`) and golden test definitions (`golden/ace-golden-v1.json`) for `ace-lab`.

## Rules
- Keep `factory/eval` completely disjoint from `main` and `factory/main` (zero shared Git ancestry).
- Never copy `golden/` into `factory/main` or the build knowledge plane.
- Run `make test` before committing any evaluator updates.
- Persist evaluation runs to serverless Firestore (`eval_runs`, `project_slug="ace-lab"`) using `tools/factory_store.py`.
- Use `.agents/` and `Antigravity` conventions only.
