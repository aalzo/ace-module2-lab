#!/usr/bin/env bash
# Regression tests for repository safety around cm fix and verify_fix.sh, using a fake `cm` (no network).
#   bash .agents/skills/codemender-guardrail/tests/test_repo_safety.sh
# 1. cm fix swapping .git for a scratch-repo symlink and editing .gitignore is detected and undone.
# 2. verify_fix.sh fails closed on an empty diff and on a hijacked .git.
set -uo pipefail
ROOT="$(git rev-parse --show-toplevel)"
SKILL="$ROOT/.agents/skills/codemender-guardrail"
TMP="$(mktemp -d)"; WT="$TMP/wt"
cleanup() { git -C "$ROOT" worktree remove --force "$WT" >/dev/null 2>&1; rm -rf "$TMP"; }
trap cleanup EXIT
git -C "$ROOT" worktree add -q --detach "$WT" HEAD
rm -rf "$WT/.agents/skills/codemender-guardrail" && cp -r "$SKILL" "$WT/.agents/skills/codemender-guardrail"   # test the working copy
git -C "$WT" add -A .agents/skills/codemender-guardrail && git -C "$WT" -c user.name=test -c user.email=test@example.invalid commit -q --allow-empty -m "test: working copy of the skill"
mkdir -p "$TMP/bin" "$TMP/scratch" && git -C "$TMP/scratch" init -q && git -C "$TMP/scratch" commit -q --allow-empty -m "Initial state for CodeMender structured thinking"
cat > "$TMP/bin/cm" <<FAKE
#!/usr/bin/env bash
args=" \$* "
[[ "\$args" == *" --help "* ]] && { echo "--bypass-warning --force-model --sandbox --quick --duration --no-reset"; exit 0; }
if [[ "\$args" == *" fix "* ]]; then
  sed -i 's/models.sequelize.query(\`SELECT \* FROM Users WHERE email = .\\\${req.body.email || .....}/FIXED_QUERY(/' routes/login.ts
  echo "// fake fix" >> routes/login.ts
  rm -f .git && ln -s "$TMP/scratch/.git" .git                 # the side effect seen live with cm 0.23.0
  printf '\n# CodeMender enforced ignores\nnode_modules\n.exploit/\n' >> .gitignore
  echo "Patch generated successfully!"; exit 0
fi
exit 0
FAKE
chmod +x "$TMP/bin/cm"
fails=0
ok() { echo "ok   - $1"; }
bad() { echo "FAIL - $1"; fails=$((fails + 1)); }

cd "$WT" || exit 1
GIT_FILE_BEFORE="$(cat .git)"
PATH="$TMP/bin:$PATH" CM_RUN_DIR="$TMP/run" GOOGLE_CLOUD_PROJECT=t CM_SANDBOX=false \
  bash .agents/skills/codemender-guardrail/scripts/cm_guardrail.sh fix deadbeef > "$TMP/fix.log" 2>&1
rc=$?
[ "$rc" = 0 ] && ok "fix exits 0 after restoring state" || { bad "fix rc=$rc"; tail -5 "$TMP/fix.log"; }
{ [ -f .git ] && [ ! -L .git ] && [ "$(cat .git)" = "$GIT_FILE_BEFORE" ]; } && ok ".git worktree link restored" || bad ".git not restored: $(ls -ld .git)"
git diff --quiet -- .gitignore && ok ".gitignore edit reverted" || bad ".gitignore still modified"
[ -s "$TMP/run/fix-deadbeef.gitignore-side-effect.diff" ] && ok "gitignore side effect recorded" || bad "no gitignore side-effect diff"
grep -q "restored .git worktree link" "$TMP/run/fix-deadbeef.side-effects.txt" && ok "git-dir swap recorded" || bad "git-dir swap not recorded"
git status --porcelain -- routes/login.ts | grep -q '^ M' && ok "real fix kept in routes/login.ts" || bad "fix lost"
[ -s "$TMP/run/fix-deadbeef.patch" ] && ok "patch evidence written" || bad "no patch evidence"

git checkout -q -- routes/login.ts
VERIFY="$WT/.agents/skills/codemender-guardrail/scripts/verify_fix.sh"
CM_RUN_DIR="$TMP/v1" bash "$VERIFY" HEAD > "$TMP/v1.log" 2>&1; rc=$?
{ [ "$rc" = 1 ] && grep -q '"verdict": "FAIL"' "$TMP/v1/verify.json" && grep -q "no changes" "$TMP/v1/verify.json"; } \
  && ok "verify fails closed on empty diff" || { bad "verify empty diff rc=$rc"; tail -3 "$TMP/v1.log"; }

cp .git "$TMP/git.file" && rm .git && ln -s "$TMP/scratch/.git" .git
CM_RUN_DIR="$TMP/v2" bash "$VERIFY" HEAD > "$TMP/v2.log" 2>&1; rc=$?
rm .git && cp "$TMP/git.file" .git
{ [ "$rc" = 1 ] && grep -q "scratch repository" "$TMP/v2/verify.json"; } && ok "verify fails closed on hijacked .git" || { bad "verify hijacked .git rc=$rc"; tail -3 "$TMP/v2.log"; }

[ "$fails" -eq 0 ] && echo "PASS (all repo-safety checks)" || { echo "FAILED: $fails"; exit 1; }
