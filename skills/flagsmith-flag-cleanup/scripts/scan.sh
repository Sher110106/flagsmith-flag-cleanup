#!/usr/bin/env bash
# List the Flagsmith flags whose code can be removed. Read-only.
# Usage: scan.sh [--min-age DAYS] [--repo PATH]...
#   --min-age DAYS  unchanged in every environment for at least DAYS (default 30)
#   --repo PATH     also count references in another checkout (repeatable)
# Prints one line per flag. Full evidence goes to .flag-cleanup/scan.json.
set -euo pipefail

here=$(cd "$(dirname "$0")" && pwd)
die() { echo "scan.sh: $1" >&2; exit 2; }
min_age=30
extra=()
recheck=
while [ $# -gt 0 ]; do
  case "$1" in
    --min-age) min_age=$2; shift 2 ;;
    --repo)
      git -C "$2" rev-parse --git-dir >/dev/null 2>&1 || die "--repo $2 is not a git checkout"
      extra+=("$(cd "$2" && pwd)"); shift 2 ;;
    --recheck) recheck=1; shift ;; # archive.sh: write recheck.json, leave scan.json and the baseline alone
    -h|--help) sed -n '2,6p' "$0" | cut -c3-; exit 0 ;;
    *) die "unknown option $1" ;;
  esac
done
case "$min_age" in '' | *[!0-9]*) die "--min-age takes a whole number of days" ;; esac

for tool in flagsmith jq git; do
  command -v "$tool" >/dev/null || die "$tool is not installed"
done
fs() { flagsmith --no-input "$@"; }

root=$(git rev-parse --show-toplevel)
cd "$root"
out=.flag-cleanup
mkdir -p "$out"
exclude=$(git rev-parse --git-path info/exclude)
grep -qx '.flag-cleanup/' "$exclude" 2>/dev/null || echo '.flag-cleanup/' >>"$exclude"
tmp=$(mktemp -d)
trap 'rm -rf "$tmp"' EXIT
result=scan.json
[ -z "$recheck" ] || result=recheck.json

# Baseline: files already modified before the cleanup, with their content hash,
# so open-pr.sh commits only the cleanup's own changes.
if [ -z "$recheck" ]; then
  git diff -z --name-only HEAD | while IFS= read -r -d '' f; do
    printf '%s\t%s\n' "$(git hash-object "./$f" 2>/dev/null || echo deleted)" "$f"
  done >"$out/baseline.txt"
fi

# Project: the bound one (flagsmith.json) or FLAGSMITH_PROJECT, as an id.
fs config --jq '.project' >"$tmp/project.json"
project=$(jq -r '.value // empty' "$tmp/project.json")
[ -n "$project" ] || die "no project. Run 'flagsmith init' or export FLAGSMITH_PROJECT=<id or name>."
case "$project" in
  *[!0-9]*) project=$(fs project get "$project" --jq '.id') ;;
esac
project_name=$(jq -r '.name // empty' "$tmp/project.json")
[ -n "$project_name" ] || project_name=$(fs project get "$project" --jq .name 2>/dev/null || true)

fs environment list --jq '[.[] | {id, name, key: .api_key}]' >"$tmp/envs.json"
n=$(jq length "$tmp/envs.json")
[ "$n" -gt 0 ] || die "project $project has no environments"

# Every list must fit in one page: a missing page would hide overrides or tags.
one_page='if type == "object" and .next then error("more than one page of results: not supported") else (.results? // .) end'
features_jq="$one_page | [.[] | {id, name, tags, archived: .is_archived, created: .created_date,
   changed: .last_modified_in_any_environment, seg: .num_segment_overrides,
   ids: (if .is_num_identity_overrides_complete == false then -1 else .num_identity_overrides end),
   on: .environment_feature_state.enabled, value: .environment_feature_state.feature_state_value}]"
states_jq="$one_page | [.[] | select(.identity == null and .feature_segment == null)
  | {f: .feature, updated: .updated_at,
     split: any(.multivariate_feature_state_values[]?; .percentage_allocation > 0)}]"
experiments_jq="$one_page | [.[] | select(.status != \"completed\") | .feature | .id? // .]"
changes_jq="$one_page | [.[] | .. | objects | .feature? | select(type == \"number\")]"

# Optional endpoints (Experimentation, change requests): 403/404 means the
# feature is not available, so there is nothing pending. Any other error fails.
optional() { # OUTFILE JQ PATH
  if ! fs api "$3" --jq "$2" >"$1" 2>"$1.err"; then
    grep -Eq 'returned 40[34] ' "$1.err" || { cat "$1.err" >&2; return 1; }
    echo '[]' >"$1"
  fi
}

# Fetch every environment in parallel.
pids=
i=0
while [ "$i" -lt "$n" ]; do
  id=$(jq -r ".[$i].id" "$tmp/envs.json")
  key=$(jq -r ".[$i].key" "$tmp/envs.json")
  fs api "api/v1/projects/$project/features/?environment=$id&page_size=999" --jq "$features_jq" >"$tmp/f$i.json" &
  pids="$pids $!"
  fs api "api/v1/environments/$key/featurestates/?page_size=999" --jq "$states_jq" >"$tmp/s$i.json" &
  pids="$pids $!"
  optional "$tmp/x$i.json" "$experiments_jq" "api/v1/environments/$key/experiments/?page_size=999" &
  pids="$pids $!"
  optional "$tmp/c$i.json" "$changes_jq" "api/v1/environments/$key/list-change-requests/?committed=false&page_size=999" &
  pids="$pids $!"
  i=$((i + 1))
done
fs api "api/v1/projects/$project/tags/?page_size=999" \
  --jq "$one_page | [.[] | {id, permanent: (.is_permanent // false), stale: (.type == \"STALE\")}]" >"$tmp/tags.json" &
pids="$pids $!"
failed=
for pid in $pids; do
  wait "$pid" || failed=1
done
[ -z "$failed" ] || die "a Flagsmith API call failed (see above)"

# Code references: every whole-token use of a flag name (strings, object keys,
# comments). Docs may name a flag without reading it, so they are skipped.
skip=(':(exclude).flag-cleanup' ':(exclude)*.md' ':(exclude)*.mdx' ':(exclude)*.rst' ':(exclude)*.txt' ':(exclude)*.adoc')
jq -r '.[].name' "$tmp/f0.json" >"$tmp/names.txt"
ere=$(sed 's/[][\.*^$+?(){}|/]/\\&/g' "$tmp/names.txt" | paste -sd'|' -)
b='[^A-Za-z0-9_-]'
grep_lines() { # LABEL DIR [TREE]: matching lines as LABEL<TAB>file:line:text
  local rc=0
  git -C "$2" grep -n -I -E "(^|$b)($ere)($b|\$)" ${3:+"$3"} -- . "${skip[@]}" >"$tmp/g" || rc=$?
  [ "$rc" -le 1 ] || die "git grep failed in $2"
  if [ -n "${3:-}" ]; then sed "s|^$3:||" "$tmp/g"; else cat "$tmp/g"; fi | sed "s|^|$1	|"
}
: >"$tmp/lines.txt"
if [ -s "$tmp/names.txt" ]; then
  grep_lines "" . >>"$tmp/lines.txt"
  for r in "${extra[@]+"${extra[@]}"}"; do grep_lines "$(basename "$r")" "$r" >>"$tmp/lines.txt"; done
  # The default branch counts too: a flag whose code is gone only on a cleanup
  # branch is still read in production until that branch merges.
  if git rev-parse -q --verify refs/remotes/origin/HEAD >/dev/null; then
    grep_lines "@default" . origin/HEAD >>"$tmp/lines.txt"
  fi
fi
jq -R -s --rawfile names "$tmp/names.txt" '
  ($names | split("\n") | map(select(length > 0) | gsub("(?<c>[.*+?^${}()|\\[\\]\\\\/])"; "\\\(.c)")) | join("|")) as $alt
  | [split("\n")[] | select(length > 0)
     | capture("^(?<label>[^\t]*)\t(?<file>[^:]+):(?<line>[0-9]+):(?<text>.*)$") as $r
     | $r.text | [scan("(?<![A-Za-z0-9_-])(" + $alt + ")(?![A-Za-z0-9_-])")[0]] | unique[]
     | {name: ., label: $r.label,
        loc: ((if $r.label == "" or $r.label == "@default" then "" else $r.label + ":" end) + $r.file + ":" + $r.line)}]
  | {refs: (map(select(.label != "@default")) | group_by(.name) | map({key: .[0].name, value: map(.loc) | unique}) | from_entries),
     default_refs: (map(select(.label == "@default")) | group_by(.name) | map({key: .[0].name, value: length}) | from_entries)}' \
  "$tmp/lines.txt" >"$tmp/refs.json"

# Names read through SDK calls that Flagsmith does not know about.
q="[\"'\`]"
sdk_re="(isFeatureEnabled|hasFeature|getFeatureValue|getExperimentFlag|useExperiment|is_feature_enabled|get_feature_value|get_experiment_flag|IsFeatureEnabled|GetFeatureValue|GetExperimentFlag)\([[:space:]]*${q}[A-Za-z0-9_.:-]+${q}"
rc=0
git grep -n -o -I -E "$sdk_re" -- . "${skip[@]}" >"$tmp/sdk.txt" || rc=$?
[ "$rc" -le 1 ] || die "git grep failed"

for f in "$tmp"/x*.json; do cat "$f"; done | jq -s 'add | unique' >"$tmp/running.json"
for f in "$tmp"/c*.json; do cat "$f"; done | jq -s 'add | unique' >"$tmp/pending.json"
i=0
while [ "$i" -lt "$n" ]; do
  jq -n --arg name "$(jq -r ".[$i].name" "$tmp/envs.json")" \
    --slurpfile f "$tmp/f$i.json" --slurpfile s "$tmp/s$i.json" \
    '{name: $name, features: $f[0], states: $s[0]}'
  i=$((i + 1))
done | jq -s '.' >"$tmp/envdata.json"

jq -n --argjson minAge "$min_age" \
  --slurpfile envs "$tmp/envdata.json" --slurpfile tags "$tmp/tags.json" --slurpfile refs "$tmp/refs.json" \
  --slurpfile running "$tmp/running.json" --slurpfile pending "$tmp/pending.json" \
  '{envs: $envs[0], tags: $tags[0], refs: $refs[0].refs, default_refs: $refs[0].default_refs,
    running: $running[0], pending: $pending[0], minAge: $minAge}' |
  jq -f "$here/classify.jq" >"$tmp/flags.json"

jq -R -s --slurpfile flags "$tmp/flags.json" '
  [split("\n")[] | select(length > 0) | capture("^(?<loc>[^:]+:[0-9]+):[A-Za-z_]+\\(\\s*.(?<name>.+).$")]
  | map(select(.name as $n | $flags[0] | all(.name != $n)))
  | group_by(.name) | map({name: .[0].name, locs: map(.loc)})' "$tmp/sdk.txt" >"$tmp/missing.json"

printf '%s\n' "${extra[@]+"${extra[@]}"}" | jq -R -s 'split("\n") | map(select(length > 0))' >"$tmp/repos.json"
jq -n --arg project "$project" --arg project_name "$project_name" --argjson minAge "$min_age" \
  --slurpfile envs "$tmp/envs.json" --slurpfile flags "$tmp/flags.json" --slurpfile missing "$tmp/missing.json" \
  --slurpfile repos "$tmp/repos.json" \
  '{scanned_at: (now | todate), project: ($project | tonumber), project_name: $project_name, min_age: $minAge,
    repos: $repos[0], environments: [$envs[0][] | {id, name}], flags: $flags[0], missing: $missing[0]}' >"$out/$result"

# Report: the smallest table that lets a person decide.
jq -r '"project \(.project_name) (\(.project)) | envs: \([.environments[].name] | join(", ")) | min-age \(.min_age)d",
  ([.flags[].verdict] | group_by(.) | map("\(length) \(.[0])") | join(", ")), ""' "$out/$result"
jq -r '
  def v: if . == null then "-" else tojson | if length > 40 then .[:38] + "..." else . end end;
  (["FLAG", "VERDICT", "KEEP", "VALUE", "REFS", "WHY"] | @tsv),
  (.flags | sort_by({remove: 0, archive: 1, keep: 2}[.verdict], .name)[]
    | [.name, .verdict, (.keep // "-"), (if .verdict == "keep" then "-" else (.value | v) end), .refs, .why] | @tsv),
  (.missing[] | [.name, "missing", "-", "-", (.locs | length), "read in code, not in Flagsmith: \(.locs[0])"] | @tsv)
' "$out/$result" | column -t -s "$(printf '\t')"
echo
echo "evidence: .flag-cleanup/$result"
