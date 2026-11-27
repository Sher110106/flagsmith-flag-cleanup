#!/usr/bin/env bash
# Offline tests for the skill's scripts. Uses fake `flagsmith` and `gh`
# commands and throwaway git repos, so no account or network is needed.
# Usage: tests/run.sh
set -uo pipefail

here=$(cd "$(dirname "$0")" && pwd)
S="$here/../skills/flagsmith-flag-cleanup/scripts"
export PATH="$here/fake:$PATH"
FAKE_DIR=$(mktemp -d)
export FAKE_DIR
work=$(mktemp -d)
trap 'rm -rf "$FAKE_DIR" "$work"' EXIT
pass=0
fail=0

ok() { pass=$((pass + 1)); echo "ok    $1"; }
bad() { fail=$((fail + 1)); echo "FAIL  $1"; }
check() { local name=$1; shift; if "$@" >/dev/null 2>&1; then ok "$name"; else bad "$name"; fi; }
refuses() { # DEBUG=1 shows the reason each refusal gave
  local name=$1 err
  shift
  if err=$("$@" 2>&1 >/dev/null); then bad "$name"; else ok "$name${DEBUG:+  <- $(echo "$err" | tail -n 1)}"; fi
}
field() { jq -r --arg n "$1" ".flags[] | select(.name == \$n) | $2" .flag-cleanup/scan.json; }
verdict() { # NAME VERDICT [KEEP] [VALUE-as-json]
  local got
  got=$(jq -c --arg n "$1" '.flags[] | select(.name == $n) | [.verdict, .keep, .value]' .flag-cleanup/scan.json)
  case "$got" in "[\"$2\""*) ;; *) bad "verdict $1 = $2 (got ${got:-nothing})"; return ;; esac
  [ -z "${3:-}" ] || [ "$(echo "$got" | jq -r '.[1]')" = "$3" ] || { bad "verdict $1 keeps $3 (got $got)"; return; }
  [ -z "${4:-}" ] || [ "$(echo "$got" | jq -c '.[2]')" = "$4" ] || { bad "verdict $1 value $4 (got $got)"; return; }
  ok "verdict $1 = $2${3:+ ($3)}"
}
why() { # NAME TEXT: a keep verdict whose reason names the rule that fired
  if grep -q "$2" <<<"$(field "$1" 'select(.verdict == "keep") | .why')"; then ok "keep $1: $2"
  else bad "keep $1: $2 (got $(field "$1" '"\(.verdict): \(.why)"'))"; fi
}

# --- Flagsmith fixtures: project 7, Development (1) and Production (2) -------
old=2026-01-01T00:00:00Z
echo '{"project": {"value": 7, "name": "shop", "source": "flagsmith.json"}}' >"$FAKE_DIR/config.json"
echo '[{"id": 1, "name": "Development", "api_key": "devkey"}, {"id": 2, "name": "Production", "api_key": "prodkey"}]' >"$FAKE_DIR/envs.json"
echo '{"count": 1, "next": null, "results": [{"id": 9, "label": "kill-switch", "is_permanent": true, "type": "NONE"}]}' >"$FAKE_DIR/tags.json"
echo '{"count": 2, "next": null, "results": [{"feature": 8, "status": "running"}, {"feature": 3, "status": "completed"}]}' >"$FAKE_DIR/experiments.json"
echo '{"count": 1, "next": null, "results": [{"id": 1, "feature_states": [{"feature": 16, "enabled": false}]}]}' >"$FAKE_DIR/change_requests.json"

features() { # ENV_ID PROMO_VALUE
  jq -n --arg old "$old" --argjson env "$1" --arg promo "$2" '
    def f($id; $name; $on): {id: $id, name: $name, tags: [], is_archived: false, created_date: $old,
      last_modified_in_any_environment: null, num_segment_overrides: 0, num_identity_overrides: null,
      is_num_identity_overrides_complete: true, environment_feature_state: {enabled: $on, feature_state_value: null}};
    {count: 20, next: null, results: [
      f(1; "checkout_v2"; true),
      f(2; "old_search"; false),
      (f(3; "ship_threshold"; true) | .environment_feature_state.feature_state_value = 50),
      (f(4; "promo"; true) | .environment_feature_state.feature_state_value = $promo),
      (f(5; "beta_theme"; false) | .num_segment_overrides = (if $env == 2 then 1 else 0 end)),
      (f(6; "kill_payments"; false) | .tags = [9]),
      f(7; "recs_v2"; $env == 1),
      f(8; "exp_button"; true),
      f(9; "ab_banner"; true),
      (f(10; "vip_only"; false) | .num_identity_overrides = (if $env == 1 then 2 else null end)),
      f(11; "young_flag"; true),
      (f(12; "retired"; false) | .is_archived = true),
      (f(13; "archived_but_used"; true) | .is_archived = true),
      f(14; "docs_only"; true),
      (f(15; "partial_ids"; true) | .is_num_identity_overrides_complete = false),
      f(16; "cr_pending"; true),
      (f(17; "archived_mixed"; $env == 2) | .is_archived = true | .tags = [9]
        | .num_segment_overrides = (if $env == 2 then 2 else 0 end)),
      f(18; "no_state"; true),
      f(19; "comma_listed"; true),
      (f(20; "null_state"; true) | if $env == 2 then .environment_feature_state = null else . end)
    ]}'
}
states() { # WITH_SPLIT DROP_FEATURE
  jq -n --arg old "$old" --argjson split "$1" --argjson drop "$2" '
    [range(1; 21) | select(. != $drop) | {feature: ., identity: null, feature_segment: null, updated_at: $old,
      multivariate_feature_state_values: []}]
    | map(if .feature == 11 then .updated_at = (now | todate) else . end)
    | map(if .feature == 9 and $split then .multivariate_feature_state_values = [{percentage_allocation: 50}] else . end)
    | {count: length, next: null, results: .}'
}
features 1 "Sale" >"$FAKE_DIR/features_1.json"
features 2 "Sale" >"$FAKE_DIR/features_2.json"
states true 0 >"$FAKE_DIR/states_devkey.json"
states false 18 >"$FAKE_DIR/states_prodkey.json"

# --- Throwaway repos: the app (with a bare origin) and a second service ------
cd "$work"
git init -q --bare origin.git
git init -q -b main "other svc"
echo "flags.isFeatureEnabled('promo')" >"other svc/banner.js"
git -C "other svc" add -A && git -C "other svc" -c user.email=t@example.com -c user.name=t commit -q -m banner
git init -q -b main app
cd app
git config user.email test@example.com
git config user.name test
git remote add origin ../origin.git
mkdir -p src test "src/my dir"
cat >src/app.js <<'EOF'
export function checkout(flags) {
  if (flags.isFeatureEnabled('checkout_v2')) return 'one-page';
  return 'multi-page';
}
export const search = (flags) => (flags.isFeatureEnabled('old_search') ? 'legacy' : 'fuzzy');
export const threshold = (flags) => flags.getFeatureValue('ship_threshold') ?? 75;
export const theme = (flags) => flags.isFeatureEnabled('beta_theme');
export const pay = (flags) => !flags.isFeatureEnabled('kill_payments');
export const recs = (flags) => flags.isFeatureEnabled('recs_v2');
export const button = (flags) => flags.isFeatureEnabled('exp_button');
export const banner = (flags) => flags.getFeatureValue('ab_banner');
export const vip = (flags) => flags.isFeatureEnabled('vip_only');
export const young = (flags) => flags.isFeatureEnabled('young_flag');
export const used = (flags) => flags.isFeatureEnabled('archived_but_used');
export const partial = (flags) => flags.isFeatureEnabled('partial_ids');
export const pending = (flags) => flags.isFeatureEnabled('cr_pending');
export const mixed = (flags) => flags.isFeatureEnabled('archived_mixed');
export const nostate = (flags) => flags.isFeatureEnabled('no_state');
export const nullstate = (flags) => flags.isFeatureEnabled('null_state');
export const ghost = (flags) => flags.isFeatureEnabled('ghost_flag');
EOF
echo "export const FLAGS = 'old_search,comma_listed';" >src/list.js
echo "export const v2 = (flags) => flags.isFeatureEnabled('checkout_v2');" >"src/my dir/x.js"
echo "export const legacy = (flags) => flags.isFeatureEnabled('checkout_v2');" >src/legacy.js
echo "test('new checkout', () => checkout(fakeFlags({ checkout_v2: true })));" >test/app.test.js
printf '# Shop\nThe `promo` and `docs_only` flags are described here.\n' >README.md
echo "// unrelated notes" >notes.js
git add -A && git commit -q -m init && git push -q -u origin main && git remote set-head origin main

# --- scan.sh: inputs that must fail or keep ----------------------------------
refuses "scan refuses a --repo that is not a checkout" "$S/scan.sh" --repo "$work/nope"
echo "500 Internal Server Error" >"$FAKE_DIR/experiments_error"
refuses "scan fails when the experiments call errors" "$S/scan.sh"
echo "404 Not Found" >"$FAKE_DIR/experiments_error"
check "scan treats a 404 from experiments as none" "$S/scan.sh"
: >"$FAKE_DIR/experiments_error"
cp "$FAKE_DIR/states_prodkey.json" "$FAKE_DIR/states.saved"
jq '.next = "page=2"' "$FAKE_DIR/states.saved" >"$FAKE_DIR/states_prodkey.json"
refuses "scan refuses a second page of results" "$S/scan.sh"
cp "$FAKE_DIR/states.saved" "$FAKE_DIR/states_prodkey.json"
(cd src && "$S/scan.sh" --min-age 30 >/dev/null)
check "scan from a subfolder still sees the whole repo" test "$(field checkout_v2 .refs)" = 4
"$S/scan.sh" --min-age 30 --repo "$work/other svc" >/dev/null
check "--repo counts references in another checkout (path with a space)" test "$(field promo .verdict)" = remove
check "--repo locations name the other checkout" grep -q 'other svc:banner.js:1' <<<"$(field promo '.locs[]')"

# --- scan.sh: the verdicts ---------------------------------------------------
echo "// work in progress, made before the cleanup" >>notes.js
rm src/legacy.js # also uncommitted work, made before the cleanup
touch "$FAKE_DIR/slow_experiments"
"$S/scan.sh" --min-age 30 >/dev/null || bad "scan runs"
rm "$FAKE_DIR/slow_experiments"
verdict checkout_v2 remove on
verdict old_search remove off
verdict ship_threshold remove on 50
verdict promo archive on
verdict docs_only archive on
verdict archived_but_used remove on
verdict comma_listed remove on
why exp_button "experiment not completed" # its experiments call was the slowest
why beta_theme "segment override in Production"
why kill_payments "permanent tag"
why recs_v2 "on in Development; off in Production"
why ab_banner "variant weights set in Development"
why vip_only "identity override in Development"
why young_flag "changed 0d ago"
why partial_ids "identity override count incomplete"
why cr_pending "change request pending"
why archived_mixed "permanent tag"
why no_state "no state recorded in Production"
why null_state "incomplete data in Production"
check "archived flag with no code is not listed" test -z "$(field retired .name)"
check "missing flag reported" test "$(jq -r '.missing[0].name' .flag-cleanup/scan.json)" = ghost_flag
check "scan.json kept out of git" git check-ignore -q .flag-cleanup/scan.json
check "baseline records files modified before the scan" test "$(cut -f2 .flag-cleanup/baseline.txt | sort | tr '\n' ' ')" = "notes.js src/legacy.js "

# --- refs.sh -----------------------------------------------------------------
check "refs finds code and unquoted test keys" test "$("$S/refs.sh" checkout_v2 | wc -l | tr -d ' ')" = 3
check "refs ignores docs" test -z "$("$S/refs.sh" docs_only)"
check "refs matches whole names only" test -z "$("$S/refs.sh" checkout_v)"
check "refs finds a name inside a comma list" test -n "$("$S/refs.sh" comma_listed)"

# --- open-pr.sh refusals -----------------------------------------------------
commits=$(git rev-list --count HEAD)
refuses "open-pr needs --test" "$S/open-pr.sh" checkout_v2
refuses "open-pr refuses a keep flag" "$S/open-pr.sh" --test true beta_theme
refuses "open-pr refuses while references remain" "$S/open-pr.sh" --test true checkout_v2
# The cleanup: keep the one-page path, drop the flag everywhere else.
sed -i.bak -e "s/  if (flags.isFeatureEnabled('checkout_v2')) return 'one-page';/  return 'one-page';/" \
  -e "/return 'multi-page';/d" src/app.js && rm src/app.js.bak
echo "export const v2 = () => true;" >"src/my dir/x.js"
echo "test('checkout', () => checkout());" >test/app.test.js
refuses "open-pr refuses when tests fail" "$S/open-pr.sh" --test false checkout_v2
cp notes.js "$work/notes.saved"
echo "// edited again during the cleanup" >>notes.js
refuses "open-pr refuses a pre-modified file edited again" "$S/open-pr.sh" --test true checkout_v2
cp "$work/notes.saved" notes.js
git switch -q -c feature/x && git commit -q --allow-empty -m "unrelated work"
refuses "open-pr refuses when HEAD has commits not on the base" "$S/open-pr.sh" --test true checkout_v2
git switch -q main && git branch -q -D feature/x
refuses "open-pr refuses when an earlier deletion hides a reference" "$S/open-pr.sh" --test true checkout_v2
check "  ...and puts everything back" test "$(git branch --show-current)" = main
check "  ...with no cleanup branch left" test -z "$(git branch --list 'flag-cleanup/*')"
check "  ...and the cleanup still uncommitted" test -n "$(git diff --name-only HEAD -- src/app.js)"
check "nothing committed by the refusals" test "$(git rev-list --count HEAD)" = "$commits"

# --- open-pr.sh success ------------------------------------------------------
git rm -q --cached src/legacy.js && git commit -q -m "Remove legacy module" && git push -q origin main
git add notes.js # staged, but not part of the cleanup
check "open-pr opens the PR" "$S/open-pr.sh" --test true --trailer "Co-Authored-By: Bot <bot@example.com>" --footer "Made by a bot." checkout_v2
check "it opened a new branch" grep -q '^flag-cleanup/' <<<"$(git branch --show-current)"
check "commit leaves out a staged pre-modified file" test -z "$(git show --name-only --format= HEAD | grep notes.js)"
check "commit includes a path with a space" grep -q 'src/my dir/x.js' <<<"$(git show --name-only --format= HEAD)"
check "commit carries the trailer" test "$(git log -1 '--format=%(trailers:key=Co-Authored-By,valueonly)')" = "Bot <bot@example.com>"
check "branch pushed" git --git-dir=../origin.git rev-parse -q --verify "refs/heads/$(git branch --show-current)"
check "PR body carries the marker" grep -q 'flagsmith-flag-cleanup: {"project":7,"flags":\["checkout_v2"\]}' "$FAKE_DIR/pr_body.md"
check "PR body ends with the footer" test "$(tail -n 1 "$FAKE_DIR/pr_body.md")" = "Made by a bot."

# --- archive.sh --------------------------------------------------------------
: >"$FAKE_DIR/calls.log"
refuses "archive --pr refuses an open PR" "$S/archive.sh" --pr 1
refuses "archive --unreferenced needs the approved names" "$S/archive.sh" --unreferenced
refuses "archive --unreferenced refuses a flag not marked archive" "$S/archive.sh" --unreferenced checkout_v2
check "dry run lists only the named flags" test "$("$S/archive.sh" --unreferenced docs_only | grep -c '^would archive')" = 1
check "dry run writes nothing" test ! -s "$FAKE_DIR/calls.log"
check "dry run leaves scan.json verdicts alone" test "$(field checkout_v2 .verdict)" = remove
features 2 "Winter sale" >"$FAKE_DIR/features_2.json" # someone edits promo after the scan
out=$("$S/archive.sh" --unreferenced promo docs_only --apply)
check "a flag changed since the scan is skipped" grep -q 'skip   promo: changed' <<<"$out"
check "only docs_only archived" test "$(cat "$FAKE_DIR/calls.log")" = "feature update docs_only --archive"
: >"$FAKE_DIR/calls.log"
echo MERGED >"$FAKE_DIR/pr_state"
cp "$FAKE_DIR/pr_body.md" "$FAKE_DIR/pr_body.saved"
sed 's/{"project":7,/{"project":8,/' "$FAKE_DIR/pr_body.saved" >"$FAKE_DIR/pr_body.md"
refuses "archive --pr refuses a PR for another project" "$S/archive.sh" --pr 1 --apply
cp "$FAKE_DIR/pr_body.saved" "$FAKE_DIR/pr_body.md"
out=$("$S/archive.sh" --pr 1 --apply)
check "a 'merged' PR whose code is still on main is skipped" grep -q 'skip   checkout_v2: verdict is now keep (still read on the default branch' <<<"$out"
check "  ...and nothing archived" test ! -s "$FAKE_DIR/calls.log"
git push -q origin HEAD:main # the merge
check "archive --pr archives after merge" "$S/archive.sh" --pr 1 --apply
check "archived the PR's flag" grep -q 'feature update checkout_v2 --archive' "$FAKE_DIR/calls.log"
check "left a comment on the PR" grep -q 'pr comment' "$FAKE_DIR/calls.log"

# --- a later scan on the cleanup branch, before any merge -------------------
git push -q -f origin "$(git rev-parse HEAD~1):main" # undo the merge
git fetch -q origin
"$S/scan.sh" --min-age 30 >/dev/null
why checkout_v2 "still read on the default branch"

echo
echo "$pass passed, $fail failed"
[ "$fail" -eq 0 ]
