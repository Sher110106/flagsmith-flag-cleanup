#!/usr/bin/env bash
# Commit the flag removals on a new branch and open a pull request. Prints the PR URL.
# Usage: open-pr.sh --test "CMD" [--base BRANCH] [--draft] [--trailer LINE]... [--footer TEXT] FLAG...
#   --test CMD      must pass before anything is pushed; "none" if the repo has no tests
#   --trailer LINE  add a trailer to the commit message (e.g. Co-Authored-By: ...)
#   --footer TEXT   append TEXT to the PR body
# Refuses if a flag is not marked remove by scan.sh or is still referenced in the
# commit, if the tests fail, or if HEAD has commits that are not on the base branch.
set -euo pipefail

here=$(cd "$(dirname "$0")" && pwd)
die() { printf 'open-pr.sh: %b\n' "$1" >&2; exit 1; }
test_cmd=
base=
draft=
flags=
trailers=
footer=
while [ $# -gt 0 ]; do
  case "$1" in
    --test) test_cmd=$2; shift 2 ;;
    --base) base=$2; shift 2 ;;
    --draft) draft=--draft; shift ;;
    --trailer) trailers="$trailers${trailers:+
}$2"; shift 2 ;;
    --footer) footer=$2; shift 2 ;;
    -*) die "unknown option $1" ;;
    *) flags="$flags $1"; shift ;;
  esac
done
[ -n "$test_cmd" ] || die "--test is required (use --test none if the repo has no tests)"
[ -n "$flags" ] || die "name at least one flag"

cd "$(git rev-parse --show-toplevel)"
scan=.flag-cleanup/scan.json
[ -f "$scan" ] || die "no scan found; run scan.sh first"
for f in $flags; do
  verdict=$(jq -r --arg f "$f" '.flags[] | select(.name == $f) | .verdict' "$scan")
  [ "$verdict" = remove ] || die "$f is not marked remove by the scan (verdict: ${verdict:-not found})"
  left=$("$here/refs.sh" "$f")
  [ -z "$left" ] || die "$f is still referenced:\n$left"
done

# Commit only the cleanup's own changes: skip files that were already modified
# before the scan and are untouched since; stop if the cleanup edited one of them.
stage=()
held=()
while IFS= read -r -d '' f; do
  before=$(awk -F'\t' -v f="$f" '$2 == f { print $1 }' .flag-cleanup/baseline.txt 2>/dev/null)
  if [ -z "$before" ]; then
    stage+=("$f")
  elif [ "$before" = "$(git hash-object "./$f" 2>/dev/null || echo deleted)" ]; then
    held+=("$f")
  else
    die "$f had changes before the cleanup started and was edited again; commit or stash the earlier changes, then retry"
  fi
done < <(git diff -z --name-only HEAD)
[ "${#stage[@]}" -gt 0 ] || die "no cleanup changes to commit"
[ "${#held[@]}" -eq 0 ] || echo "note: left out, modified before the cleanup: ${held[*]}" >&2
untracked=$(git ls-files --others --exclude-standard)
[ -z "$untracked" ] || echo "note: untracked files are not committed: $(echo $untracked)" >&2

tested="no tests in this repo"
if [ "$test_cmd" != none ]; then
  log=$(mktemp)
  sh -c "$test_cmd" >"$log" 2>&1 || { tail -n 25 "$log" >&2; die "tests failed; nothing was committed or pushed"; }
  tested="\`$test_cmd\` passed"
  [ "${#held[@]}" -eq 0 ] || tested="$tested (with earlier uncommitted changes present)"
fi

# The PR must contain the cleanup and nothing else: start from the base branch.
base=${base:-$(gh repo view --json defaultBranchRef --jq .defaultBranchRef.name)}
git fetch -q origin "$base" || die "could not fetch origin/$base"
ahead=$(git rev-list --count "origin/$base..HEAD")
[ "$ahead" -eq 0 ] || die "HEAD has $ahead commit(s) that are not on origin/$base; start the cleanup from an up-to-date $base"

start=$(git rev-parse HEAD)
orig=$(git branch --show-current || true)
branch="flag-cleanup/$(date +%Y%m%d-%H%M%S)"
list=$(echo $flags | sed 's/ /, /g')
git switch -q -c "$branch"
undo() { # back to where we started, changes uncommitted, branch gone
  git reset -q --soft "$start"
  git reset -q -- "${stage[@]}" 2>/dev/null || true
  if [ -n "$orig" ]; then git switch -q "$orig"; else git switch -q --detach "$start"; fi
  git branch -q -D "$branch"
  die "$1"
}
# Pathspec commit: only these files, whatever else is staged.
git --literal-pathspecs commit -q -m "Remove stale feature flags: $list" \
  -m "Each flag had the same state in every Flagsmith environment, with no overrides. Evidence is in the pull request." \
  ${trailers:+-m "$trailers"} -- "${stage[@]}" || undo "commit failed"
for f in $flags; do
  left=$("$here/refs.sh" "$f" --tree HEAD)
  [ -z "$left" ] || undo "$f is still referenced in the commit (an earlier uncommitted change hid it):\n$left"
done
stat=$(git diff --shortstat "$start" HEAD | sed 's/^ *//')
git push -q -u origin "$branch" || undo "push failed"

body=$(jq -r --arg flags "$flags" --arg tested "$tested" --arg stat "$stat" '
  ($flags | split(" ") | map(select(length > 0))) as $names
  | [.flags[] | select(.name as $n | $names | index($n))] as $fl
  | (if ($fl | length) == 1 then "1 feature flag" else "\($fl | length) feature flags" end) as $count
  | "Removes \($count) that Flagsmith serves the same way in every environment, and the code paths they no longer choose between.",
    "",
    "| Flag | Code kept | Value served | Evidence |",
    "|---|---|---|---|",
    ($fl[] | "| `\(.name)` | \(.keep) path | \(if .value == null then "-" else "`\(.value | tojson)`" end) | \(.why); no segment or identity overrides |"),
    "",
    "**Diff:** \($stat). **Tests:** \($tested).",
    "",
    "### After merge",
    "The flags still exist in Flagsmith. Once this is merged, archive them with `scripts/archive.sh --pr <this PR>` (it checks the merge and rechecks each flag first), or by hand. Archived flags are still served to SDKs, so archiving cannot change behaviour, and it can be undone:",
    "",
    "```sh",
    ($fl[] | "flagsmith feature update \(.name) --archive    # undo: --unarchive"),
    "```",
    "",
    "<sub>Opened by the flagsmith-flag-cleanup agent skill. Scan: \(.scanned_at), project \(.project_name), min-age \(.min_age)d.</sub>",
    "<!-- flagsmith-flag-cleanup: \({project, flags: $names} | tojson) -->"
' "$scan")
[ -z "$footer" ] || body="$body

$footer"

url=$(gh pr create --base "$base" --head "$branch" --title "Remove stale feature flags: $list" --body "$body" $draft)
jq -n --arg url "$url" --arg flags "$flags" '{url: $url, flags: ($flags | split(" ") | map(select(length > 0)))}' >.flag-cleanup/pr.json
echo "$url"
