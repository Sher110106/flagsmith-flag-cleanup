#!/usr/bin/env bash
# Measure one headless Claude Code run on a fresh clone of the demo repo.
# Usage: evals/run-eval.sh [--no-skill] [DEMO_REPO_URL]
# Prints turns, time, cost, tokens and context growth; keeps the transcript in
# the temp dir it names. A run opens a real PR and archives a real flag, so
# run demo/reset-demo.sh (and close the PR) before measuring again.
set -euo pipefail

here=$(cd "$(dirname "$0")" && pwd)
skill=1
[ "${1:-}" = --no-skill ] && { skill=; shift; }
repo=${1:-https://github.com/Sher110106/flagsmith-flag-cleanup-demo.git}

run=$(mktemp -d)
git clone -q "$repo" "$run/demo"
cd "$run/demo"
npm install --silent >/dev/null 2>&1 && git checkout -q -- package-lock.json
if [ -n "$skill" ]; then
  mkdir -p .claude/skills
  cp -R "$here/../skills/flagsmith-flag-cleanup" .claude/skills/
  echo '.claude/' >>.git/info/exclude
fi

claude -p "$(cat "$here/prompt.txt")" --output-format stream-json --verbose \
  --dangerously-skip-permissions --no-session-persistence >"$run/stream.jsonl"

tail -n 1 "$run/stream.jsonl" | jq -c '{num_turns, duration_ms, total_cost_usd, model: (.modelUsage | keys[0]),
  usage: (.usage | {input_tokens, cache_creation_input_tokens, cache_read_input_tokens, output_tokens})}'
jq -r 'select(.type == "assistant") | .message | [.id, (.usage.input_tokens + .usage.cache_creation_input_tokens + .usage.cache_read_input_tokens)] | @tsv' \
  "$run/stream.jsonl" | awk -F'\t' '!seen[$1]++ { n++; last = $2; if (n == 1) first = $2 }
  END { printf "context: %d at start, %d at end, +%d from the work\n", first, last, last - first }'
echo "transcript: $run/stream.jsonl"
