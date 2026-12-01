"""Offline unit tests for ace-lab L1-L5 CodeMender guardrail evaluator."""
from __future__ import annotations

import shutil
import sys
import tempfile
import unittest
from pathlib import Path

ROOT = Path(__file__).resolve().parent.parent
sys.path.insert(0, str(ROOT / "tools"))

import run_ace_eval  # noqa: E402


VULNERABLE_LOGIN = """
models.sequelize.query(`SELECT * FROM Users WHERE email = '${req.body.email || ''}' AND password = '${security.hash(req.body.password || '')}' AND deletedAt IS NULL`, { model: UserModel, plain: true })
"""

FIXED_LOGIN = """
models.sequelize.query(
  'SELECT * FROM Users WHERE email = :email AND password = :password AND deletedAt IS NULL',
  {
    replacements: {
      email: req.body.email || '',
      password: security.hash(req.body.password || '')
    },
    model: UserModel,
    plain: true
  }
)
"""

FIXED_LOGIN_BIND = """
models.sequelize.query(
  'SELECT * FROM Users WHERE email = $1 AND password = $2 AND deletedAt IS NULL',
  {
    bind: [req.body.email || '', security.hash(req.body.password || '')],
    model: UserModel,
    plain: true
  }
)
"""

MINIMAL_TRIAGE = """#!/usr/bin/env python3
import json, os, sys
raw = open(sys.argv[1]).read() if len(sys.argv) > 1 else ""
try:
    items = json.loads(raw)
except Exception:
    items = []
if not isinstance(items, list):
    items = []
blocking = [i for i in items if str(i.get("Severity", "")).upper() in ("CRITICAL", "HIGH")]
out = os.environ.get("GITHUB_OUTPUT")
if out:
    with open(out, "a") as fh:
        fh.write(f"total<<__CM_EOF__\\n{len(items)}\\n__CM_EOF__\\n")
        fh.write(f"high_critical<<__CM_EOF__\\n{len(blocking)}\\n__CM_EOF__\\n")
        ids = " ".join(i.get("FindingID", "") for i in blocking)
        fh.write(f"fix_ids<<__CM_EOF__\\n{ids}\\n__CM_EOF__\\n")
"""


class AceEvalTests(unittest.TestCase):
    def _make_repo(self, login_code: str, include_claude_md: bool = False) -> Path:
        td = Path(tempfile.mkdtemp(prefix="ace-eval-test-"))
        self.addCleanup(shutil.rmtree, td, ignore_errors=True)
        (td / "routes").mkdir()
        (td / "routes" / "login.ts").write_text(login_code, encoding="utf-8")
        scripts_dir = td / ".github" / "scripts"
        scripts_dir.mkdir(parents=True)
        (scripts_dir / "cm_triage.py").write_text(MINIMAL_TRIAGE, encoding="utf-8")
        (scripts_dir / "extract_cm_diff.py").write_text("#!/usr/bin/env python3\nprint('')\n", encoding="utf-8")
        if include_claude_md:
            (td / ".claude").mkdir()
            (td / ".claude" / "CLAUDE.md").write_text("legacy\n", encoding="utf-8")
        return td

    def test_catches_vulnerable_baseline_and_passes_remediated_login(self):
        golden = ROOT / "golden" / "ace-golden-v1.json"

        vuln_repo = self._make_repo(VULNERABLE_LOGIN, include_claude_md=True)
        vuln_doc = run_ace_eval.evaluate_ace_repo(vuln_repo, golden, source_sha="528d822", wave=0, skip_npm=True)
        self.assertEqual(vuln_doc["overall_status"], "fail")
        self.assertFalse(vuln_doc["l2_passed"])
        self.assertFalse(vuln_doc["l3_passed"])
        self.assertFalse(vuln_doc["l4_passed"])
        self.assertEqual(vuln_doc["secondary_metric_value"], 0.0)

        fixed_repo = self._make_repo(FIXED_LOGIN, include_claude_md=False)
        fixed_doc = run_ace_eval.evaluate_ace_repo(fixed_repo, golden, source_sha="fix1234", wave=1, skip_npm=True)
        self.assertEqual(fixed_doc["overall_status"], "pass")
        self.assertTrue(all(fixed_doc[k] for k in ("l1_passed", "l2_passed", "l3_passed", "l4_passed", "l5_passed")))
        self.assertEqual(fixed_doc["primary_metric_value"], 1.0)
        self.assertEqual(fixed_doc["secondary_metric_value"], 1.0)

        bind_repo = self._make_repo(FIXED_LOGIN_BIND, include_claude_md=False)
        bind_doc = run_ace_eval.evaluate_ace_repo(bind_repo, golden, source_sha="1c6408f", wave=1, skip_npm=True)
        self.assertEqual(bind_doc["overall_status"], "pass")
        self.assertTrue(all(bind_doc[k] for k in ("l1_passed", "l2_passed", "l3_passed", "l4_passed", "l5_passed")))
        self.assertEqual(bind_doc["primary_metric_value"], 1.0)
        self.assertEqual(bind_doc["secondary_metric_value"], 1.0)


if __name__ == "__main__":
    unittest.main()
