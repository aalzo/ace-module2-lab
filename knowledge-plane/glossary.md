# Glossary

| Term | Definition |
|---|---|
| CodeMender (cm) | Google CodeMender CLI v0.2.0 used to scan source directories (cm find), emit JSON reports (cm report -f json), and generate vulnerability patches (cm fix). |
| Blocking Finding | Any CodeMender vulnerability finding rated HIGH or CRITICAL by .github/scripts/cm_triage.py that fails the deployment security gate until remediated. |
| Remediation PR | A pull request opened from branch factory/cm-fix-<issue> targeting factory/main containing the CodeMender patch, verification logs, and cross-family review verdict. |
