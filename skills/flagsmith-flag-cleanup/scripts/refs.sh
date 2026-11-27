#!/usr/bin/env bash
# Print each line that names a flag (string, key, or comment), as file:line: code.
# Usage: refs.sh FLAG [--repo PATH]... [--tree COMMIT]
#   --tree COMMIT  search that commit instead of the working tree
# Prints nothing once the flag is gone from the code. Doc files are skipped.
set -euo pipefail

flag=${1:?usage: refs.sh FLAG [--repo PATH]... [--tree COMMIT]}
shift
repos=(.)
tree=
while [ $# -gt 0 ]; do
  case "$1" in
    --repo)
      git -C "$2" rev-parse --git-dir >/dev/null 2>&1 || { echo "refs.sh: --repo $2 is not a git checkout" >&2; exit 2; }
      repos+=("$2"); shift 2 ;;
    --tree) tree=$2; shift 2 ;;
    *) echo "refs.sh: unknown option $1" >&2; exit 2 ;;
  esac
done

re=$(printf '%s' "$flag" | sed 's/[][\.*^$+?(){}|/]/\\&/g')
b='[^A-Za-z0-9_-]'
skip=(':(exclude).flag-cleanup' ':(exclude)*.md' ':(exclude)*.mdx' ':(exclude)*.rst' ':(exclude)*.txt' ':(exclude)*.adoc')
for repo in "${repos[@]}"; do
  prefix=
  [ "$repo" = . ] || prefix="$repo:"
  dir=$repo
  [ "$repo" != . ] || dir=$(git rev-parse --show-toplevel)
  rc=0
  out=$(git -C "$dir" grep -n -I -E "(^|$b)${re}($b|\$)" ${tree:+"$tree"} -- . "${skip[@]}") || rc=$?
  [ "$rc" -le 1 ] || { echo "refs.sh: git grep failed in $repo" >&2; exit 2; }
  [ -z "$out" ] && continue
  printf '%s\n' "$out" | sed -E "s|^${tree:+$tree:}||; s|^([^:]+:[0-9]+:)[[:space:]]*|$prefix\1 |" | cut -c1-160
done
