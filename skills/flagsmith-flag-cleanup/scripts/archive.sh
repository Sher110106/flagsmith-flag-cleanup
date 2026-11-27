#!/usr/bin/env bash
# Archive cleaned-up flags in Flagsmith. Dry run unless --apply.
# Usage: archive.sh --pr URL|NUMBER [--apply]          the flags a merged cleanup PR removed
#        archive.sh --unreferenced FLAG... [--apply]   approved flags the scan found no code for
# Re-checks each flag first and skips any that changed since the scan. Never deletes.
set -euo pipefail

here=$(cd "$(dirname "$0")" && pwd)
die() { echo "archive.sh: $1" >&2; exit 1; }
pr=
unreferenced=
apply=
named=
while [ $# -gt 0 ]; do
  case "$1" in
    --pr) pr=$2; shift 2 ;;
    --unreferenced) unreferenced=1; shift ;;
    --apply) apply=1; shift ;;
    -*) die "unknown option $1" ;;
    *) named="$named $1"; shift ;;
  esac
done
[ -n "$pr" ] || [ -n "$unreferenced" ] || die "pass --pr URL, or --unreferenced with the approved flag names"
[ -z "$pr" ] || [ -z "$unreferenced" ] || die "--pr and --unreferenced are separate runs"

cd "$(git rev-parse --show-toplevel)"
scan=.flag-cleanup/scan.json
[ -f "$scan" ] || die "no scan found; run scan.sh first"
project=$(jq -r .project "$scan")

if [ -n "$pr" ]; then
  [ -z "$named" ] || die "--pr archives exactly the flags its PR removed; name no flags"
  info=$(gh pr view "$pr" --json state,url,body)
  state=$(echo "$info" | jq -r .state)
  [ "$state" = MERGED ] || die "the PR is $state, not merged. Archive after it merges."
  marker=$(echo "$info" | jq -c '.body | capture("<!-- flagsmith-flag-cleanup: (?<j>.*) -->").j | fromjson')
  [ -n "$marker" ] || die "the PR has no flagsmith-flag-cleanup marker"
  [ "$(echo "$marker" | jq -r .project)" = "$project" ] ||
    die "the PR is for Flagsmith project $(echo "$marker" | jq -r .project), the scan for $project"
  flags=$(echo "$marker" | jq -r '.flags[]')
  for f in $flags; do
    [ "$(jq -r --arg f "$f" '.flags[] | select(.name == $f) | .verdict' "$scan")" = remove ] ||
      die "$f is in the PR but was not marked remove by this repo's scan"
  done
  # The merge must be visible locally: the recheck reads the default branch.
  git fetch -q origin || die "could not fetch origin"
else
  [ -n "$named" ] || die "name the flags the user approved for archiving"
  flags=$named
  for f in $flags; do
    [ "$(jq -r --arg f "$f" '.flags[] | select(.name == $f) | .verdict' "$scan")" = archive ] ||
      die "$f was not marked archive by the scan"
  done
fi

# Fresh scan into recheck.json; scan.json stays the record of what was approved.
# A flag goes ahead only if its Flagsmith state is exactly as it was then.
args=()
while IFS= read -r r; do [ -z "$r" ] || args+=(--repo "$r"); done < <(jq -r '.repos[]?' "$scan")
"$here/scan.sh" --recheck --min-age "$(jq .min_age "$scan")" "${args[@]+"${args[@]}"}" >/dev/null
[ "$(jq -r .project .flag-cleanup/recheck.json)" = "$project" ] ||
  die "the CLI now points at a different Flagsmith project than the scan"
print='.flags[] | select(.name == $f) | {verdict, why, envs}'
done_list=
for f in $flags; do
  before=$(jq -c --arg f "$f" "$print | .envs" "$scan")
  now=$(jq -c --arg f "$f" "$print" .flag-cleanup/recheck.json)
  verdict=$(echo "$now" | jq -r '.verdict // "missing"')
  if [ -z "$now" ]; then
    echo "skip   $f: not found (already archived?)"
  elif [ "$(echo "$now" | jq -c .envs)" != "$before" ]; then
    echo "skip   $f: changed in Flagsmith since the scan"
  elif [ "$verdict" != archive ] && { [ -n "$unreferenced" ] || [ "$verdict" != remove ]; }; then
    echo "skip   $f: verdict is now $verdict ($(echo "$now" | jq -r .why))"
  elif [ -z "$apply" ]; then
    echo "would archive $f (unchanged since the scan)"
  elif err=$(flagsmith --no-input feature update "$f" --archive 2>&1 >/dev/null); then
    echo "archived $f | undo: flagsmith feature update $f --unarchive"
    done_list="$done_list $f"
  else
    echo "failed $f: $(echo "$err" | head -n 1)"
  fi
done

[ -n "$apply" ] || { echo "dry run: nothing changed. Re-run with --apply once approved."; exit 0; }
if [ -n "$pr" ] && [ -n "$done_list" ]; then
  body="Archived in Flagsmith:$(for f in $done_list; do printf '\n- `%s` (undo: `flagsmith feature update %s --unarchive`)' "$f" "$f"; done)"
  gh pr comment "$pr" --body "$body" >/dev/null && echo "noted on the PR"
fi
