#!/usr/bin/env bash
set -euo pipefail

gitleaks=$1
fixture=$2
scan="$PWD/quality/scan-git-history.sh"
export GITLEAKS_CONFIG="$fixture/gitleaks.toml"
export REAL_GIT
REAL_GIT=$(command -v git)

mkdir -p "$fixture/repo" "$fixture/older-git"
cat > "$GITLEAKS_CONFIG" <<'CONFIG'
[[rules]]
id = "merge-scan-fixture"
description = "Synthetic merge history marker"
regex = '''MERGE_SCAN_FIXTURE_[a-z]+'''
CONFIG
cat > "$fixture/older-git/git" <<'GIT'
#!/usr/bin/env bash
for arg in "$@"; do
  case "$arg" in
    --diff-merges=remerge) exit 129 ;;
    --diff-merges=first-parent) [ "${REJECT_FIRST_PARENT:-}" != true ] || exit 129 ;;
  esac
done
exec "$REAL_GIT" "$@"
GIT
chmod +x "$fixture/older-git/git"

cd "$fixture/repo"
git init --quiet
git config user.name "Scan fixture"
git config user.email "fixture@example.invalid"
git commit --quiet --allow-empty -m Base
base=$(git rev-parse HEAD)
base_tree=$(git rev-parse 'HEAD^{tree}')
left=$(git commit-tree "$base_tree" -p "$base" -m Left)
side_blob=$(printf '%s\n' MERGE_SCAN_FIXTURE_side | git hash-object -w --stdin)
side_tree=$(printf '100644 blob %s\tside.txt\n' "$side_blob" | git mktree)
side_commit=$(git commit-tree "$side_tree" -p "$base" -m 'Side branch adds marker')
right=$(git commit-tree "$base_tree" -p "$side_commit" -m 'Side branch removes marker')
third=$(git commit-tree "$base_tree" -p "$base" -m Third)
fourth=$(git commit-tree "$base_tree" -p "$base" -m Fourth)
printf '%s\n' MERGE_SCAN_FIXTURE_two > two-parent.txt
git add two-parent.txt
two_parent=$(git commit-tree "$(git write-tree)" -p "$left" -p "$right" -m 'Two-parent merge')
printf '%s\n' MERGE_SCAN_FIXTURE_octopus > octopus.txt
git add octopus.txt
octopus=$(git commit-tree "$(git write-tree)" -p "$two_parent" -p "$third" -p "$fourth" -m 'Octopus merge')
tip=$(git commit-tree "$(git write-tree)" -p "$octopus" -m 'Clean tip')

scan_pr() {
  GITHUB_EVENT_NAME=pull_request PR_BASE_SHA="$base" PR_HEAD_SHA="$1" bash "$scan" "$gitleaks"
}

assert_merge_findings() {
  local status=0 report
  report=$(scan_pr "$octopus" 2>&1) || status=$?
  if [ "$status" -ne 1 ] ||
    ! grep -Fq "$side_commit" <<< "$report" ||
    ! grep -Fq "$two_parent" <<< "$report" ||
    ! grep -Fq "$octopus" <<< "$report"; then
    printf '%s\n' "$report" >&2
    return 1
  fi
}

scan_pr "$left"
assert_merge_findings
PATH="$fixture/older-git:$PATH" assert_merge_findings
PATH="$fixture/older-git:$PATH" REJECT_FIRST_PARENT=true assert_merge_findings

# A push payload with no listed commits scans the tip alone, even with an
# octopus merge in its ancestry.
printf '{"commits":[]}\n' > "$fixture/push.json"
GITHUB_EVENT_NAME=push PUSH_BEFORE_SHA=0000000000000000000000000000000000000000 \
  PUSH_AFTER_SHA="$tip" GITHUB_EVENT_PATH="$fixture/push.json" bash "$scan" "$gitleaks"
