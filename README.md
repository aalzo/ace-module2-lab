# ACE Module 2 Security Guardrail Evaluation Control Tower (`factory/eval`)

Independent L1–L5 evaluator for `aalzo/ace-module2-lab` (`ace-lab`) feeding structured scorecards into the shared Multi-Project Scion Observatory Dashboard (`boutique-eval-dashboard`).

## Quickstart
```bash
make test
python3 tools/run_ace_eval.py --repo-dir /path/to/ace-module2-lab --wave 1 --record-firestore
```
