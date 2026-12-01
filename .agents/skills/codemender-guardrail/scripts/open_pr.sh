#!/usr/bin/env bash
# Open (or update) the CodeMender remediation PR against factory/main.
#
#   open_pr.sh [title]
#
# Uses the current branch (must be factory/cm-fix-*), body = $CM_RUN_DIR/decision.md.
# Never prints credentials: gh reads GH_TOKEN from the environment if it is not
# already authenticated (falls back to GITHUB_TOKEN / SCION_GIT_TOKEN).
set -euo pipefail
cd "$(git rev-parse --show-toplevel)"

BASE_BRANCH="${BASE_BRANCH:-factory/main}"
BRANCH="$(git rev-parse --abbrev-ref HEAD)"
case "$BRANCH" in
  factory/cm-fix-*) ;;
  *) echo "refusing: branch '$BRANCH' is not factory/cm-fix-*" >&2; exit 2 ;;
esac
BODY="${CM_RUN_DIR:?set CM_RUN_DIR}/decision.md"
[ -s "$BODY" ] || { echo "missing $BODY (run decision_summary.py first)" >&2; exit 2; }
REPO="$(git config --get remote.origin.url | sed -E 's#^https://([^@]+@)?github.com/##; s#^git@github.com:##; s#\.git$##')"

if ! gh auth status >/dev/null 2>&1; then
  if [ -z "${GH_TOKEN:-}" ]; then
    GH_TOKEN="${GITHUB_TOKEN:-${SCION_GIT_TOKEN:-}}"
    export GH_TOKEN
  fi
fi

TITLE="${1:-$(git log -1 --format=%s)}"
git push -u origin "HEAD:$BRANCH" >/dev/null 2>&1 || git push -u origin "HEAD:$BRANCH"

existing="$(gh pr list -R "$REPO" --head "$BRANCH" --base "$BASE_BRANCH" --state open --json url -q '.[0].url' 2>/dev/null || true)"
if [ -n "$existing" ]; then
  gh pr edit "$existing" -R "$REPO" --body-file "$BODY" >/dev/null
  echo "$existing"
  exit 0
fi
for l in security codemender; do
  gh label create "$l" -R "$REPO" --force >/dev/null 2>&1 || true
done
gh pr create -R "$REPO" --base "$BASE_BRANCH" --head "$BRANCH" --title "$TITLE" \
  --body-file "$BODY" --label security --label codemender
