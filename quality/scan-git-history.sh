#!/usr/bin/env bash
set -euo pipefail

gitleaks=$1
if [ "$GITHUB_EVENT_NAME" = pull_request ]; then
  if ! [[ "$PR_BASE_SHA" =~ ^[0-9a-f]{40}$ && "$PR_HEAD_SHA" =~ ^[0-9a-f]{40}$ ]]; then
    echo "::error::Pull request scan endpoints are unavailable"
    exit 1
  fi
  range=("$PR_BASE_SHA..$PR_HEAD_SHA")
elif [ "$GITHUB_EVENT_NAME" = push ]; then
  if ! [[ "$PUSH_AFTER_SHA" =~ ^[0-9a-f]{40}$ ]] ||
    ! git rev-parse --verify "$PUSH_AFTER_SHA^{commit}" >/dev/null; then
    echo "::error::Push scan endpoint is unavailable"
    exit 1
  fi
  if [[ "$PUSH_BEFORE_SHA" =~ ^[0-9a-f]{40}$ ]] &&
    git merge-base --is-ancestor "$PUSH_BEFORE_SHA" "$PUSH_AFTER_SHA" 2>/dev/null; then
    range=("$PUSH_BEFORE_SHA..$PUSH_AFTER_SHA")
  else
    first=$(jq -er '.commits | arrays | if length == 0 then "" else .[0].id end | strings' \
      "$GITHUB_EVENT_PATH")
    if [ -z "$first" ]; then
      range=(--no-walk "$PUSH_AFTER_SHA")
    elif ! [[ "$first" =~ ^[0-9a-f]{40}$ ]] ||
      ! git merge-base --is-ancestor "$first" "$PUSH_AFTER_SHA"; then
      echo "::error::First pushed commit is unavailable or outside the push history"
      exit 1
    elif parent=$(git rev-parse --verify "$first^" 2>/dev/null); then
      range=("$parent..$PUSH_AFTER_SHA")
    else
      range=("$PUSH_AFTER_SHA")
    fi
  fi
else
  range=(--all)
fi
if ! commits=$(git rev-list --max-count=1 "${range[@]}" --) || [ -z "$commits" ]; then
  echo "::error::Gitleaks scan range is empty or unavailable"
  exit 1
fi

scan() {
  "$gitleaks" detect --source . --redact --config "$GITLEAKS_CONFIG" -v --log-opts="$*"
}

if git rev-list --diff-merges=remerge --max-count=0 HEAD -- >/dev/null 2>&1; then
  # Remerge diffs show what two-parent merges introduce. Git only computes
  # them for two parents, so compare octopus merges against their first parent.
  ordinary=$(git rev-list --max-count=1 --max-parents=2 "${range[@]}" --)
  octopus=$(git rev-list --max-count=1 --min-parents=3 "${range[@]}" --)
  status=0
  if [ -n "$ordinary" ]; then
    scan --diff-merges=remerge --max-parents=2 "${range[@]}" || status=$?
  fi
  if [ -n "$octopus" ]; then
    scan --diff-merges=first-parent --min-parents=3 "${range[@]}" || status=$?
  fi
  exit "$status"
elif git rev-list --diff-merges=first-parent --max-count=0 HEAD -- >/dev/null 2>&1; then
  # Select the diff parent without restricting which commits are traversed.
  scan --diff-merges=first-parent "${range[@]}"
else
  scan -m "${range[@]}"
fi
