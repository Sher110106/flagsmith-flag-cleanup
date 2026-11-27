#!/usr/bin/env bash
# Create the demo-shop Flagsmith project: 3 environments, 7 flags in different states.
# Usage: demo/seed-flagsmith.sh ORGANISATION DEMO_CHECKOUT [PROJECT_NAME]
#   ORGANISATION   id or name (see `flagsmith organisation list`)
#   DEMO_CHECKOUT  your clone of flagsmith-flag-cleanup-demo; gets a new flagsmith.json
#   PROJECT_NAME   default demo-shop
# Needs `flagsmith login` first.
set -euo pipefail

org=${1:?usage: seed-flagsmith.sh ORGANISATION DEMO_CHECKOUT}
cd "${2:?usage: seed-flagsmith.sh ORGANISATION DEMO_CHECKOUT}"
fs() { flagsmith --no-input "$@"; }

name=${3:-demo-shop}
project=$(fs project create "$name" --organisation "$org" --json --jq .id)
for env in Development Staging Production; do
  fs environment create "$env" -p "$project" >/dev/null
done
dev=$(fs environment list -p "$project" --jq '.[] | select(.name == "Development") | .api_key')
prod=$(fs environment list -p "$project" --jq '.[] | select(.name == "Production") | .api_key')
fs init -p "$project" -e "$dev" --yes >/dev/null

# Settled: same everywhere, safe to remove.
fs feature create new_checkout_flow --enabled --description "One-page checkout (rolled out to everyone)"
fs feature create legacy_search --description "Old whole-word search (switched off)"
fs feature create free_shipping_threshold --enabled --value 50 --description "Order total for free shipping"
# Settled, and no code reads it.
fs feature create promo_banner_2025 --enabled --value "Holiday sale" --description "2025 holiday banner"
# Still doing work: a segment override, a permanent tag, a rollout in progress.
fs feature create dark_mode --description "Dark theme, beta testers only"
fs feature create payments_kill_switch --description "Stops card payments during an incident"
fs feature create recommendations_v2 --enabled --description "New recommendation model, rolling out"

fs segment create beta_testers --description "Shoppers in the beta programme" \
  --rules '{"type":"ALL","rules":[{"type":"ANY","conditions":[{"property":"beta","operator":"EQUAL","value":"true"}]}]}'
fs flag update dark_mode --enable --segment beta_testers -e "$prod" --yes >/dev/null
fs flag update recommendations_v2 --disable -e "$prod" --yes >/dev/null

tag=$(fs api "api/v1/projects/$project/tags/" -f label=kill-switch -f color='#E5534B' -F is_permanent=true --jq .id)
kill=$(fs feature get payments_kill_switch --jq .id)
echo "{\"tags\":[$tag]}" | fs api "api/v1/projects/$project/features/$kill/" -X PATCH --input - >/dev/null

echo "Seeded project $name ($project). Try: flagsmith flag list"
