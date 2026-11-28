# flagsmith-flag-cleanup

An [Agent Skill](https://agentskills.io) that pays down feature-flag debt with the [Flagsmith CLI](https://github.com/Flagsmith/flagsmith-cli). It finds the flags Flagsmith now serves the same way to everyone, deletes the code they no longer choose between, opens a pull request that passed the tests, and archives the flags once that PR merges.

Built for Toggle Wars, Track 04 (Flagsmith Agent Skills).

**Demo video (2:54):** [watch on YouTube](https://youtu.be/CMNf8WUoIcg) or [download the mp4](https://github.com/Sher110106/flagsmith-flag-cleanup/releases/download/v1.0.1/flagsmith-flag-cleanup-demo.mp4). One live Claude Code session on the demo repo: the scan, the approval, the pull request, a refused request to archive before the merge, and the archive after it.

## The problem

A flag is meant to be temporary. Once a rollout reaches everyone, the flag and its dead branch should go, but nobody's sprint has room for that, so they pile up. Flagsmith can tag flags as stale, but only on paid plans, and the tag is where it stops: someone still has to find the code, delete the right branch, fix the tests, open the PR and remember to archive the flag afterwards. Flagsmith's own [Code References post](https://www.flagsmith.com/blog/code-references-announcement) names "a pull request that removes a stale flag" as the next step it has not built yet.

This skill does that whole job, on any Flagsmith plan, Cloud or self-hosted.

## What a run looks like

Real output from the [demo repo](https://github.com/Sher110106/flagsmith-flag-cleanup-demo). Its flags were created the same day, hence `--min-age 0`; the default is 30 days.

```
$ scripts/scan.sh --min-age 0
project demo-shop (56759) | envs: Development, Staging, Production | min-age 0d
1 archive, 3 keep, 3 remove

FLAG                     VERDICT  KEEP  VALUE           REFS  WHY
free_shipping_threshold  remove   on    50              3     on in all 3 envs, unchanged 0d
legacy_search            remove   off   -               2     off in all 3 envs, unchanged 0d
new_checkout_flow        remove   on    -               8     on in all 3 envs, unchanged 0d
promo_banner_2025        archive  on    "Holiday sale"  0     not referenced in code
dark_mode                keep     -     -               2     segment override in Production
payments_kill_switch     keep     -     -               3     permanent tag
recommendations_v2       keep     -     -               2     on in Development, Staging; off in Production
gift_cards               missing  -     -               1     read in code, not in Flagsmith: src/home.js:11
```

Then the agent asks which flags to clean up, and for each one it approves:

1. Lists every line that names the flag (`refs.sh`).
2. Rewrites each read as the kept path or the inlined value, deletes the dead path and whatever only it used (functions, fallbacks, tests of the dead path).
3. Confirms no reference is left, runs the tests, and opens the PR (`open-pr.sh`).
4. After you merge, archives the flags (`archive.sh`), after checking that nobody changed them in Flagsmith since the scan.

Example: [the PR the skill opened on the demo repo](https://github.com/Sher110106/flagsmith-flag-cleanup-demo/pull/7), with no human edits. It keeps the one-page checkout and fuzzy search, inlines the threshold of `50`, deletes the tests of the dead paths, and lists the evidence and the archive commands. After the merge, the skill archived the flags and left the undo commands on the PR. The demo repo's main was then reverted, so the next run has work to do.

## Which flags it removes

A flag is **settled**, and its code can go, only when all of these hold. The first rule a flag fails is the WHY you see, and any missing or unclear data means `keep`.

| Check | Source |
|---|---|
| State recorded in every environment, with no missing fields | features list and feature states, per environment |
| No permanent tag (kill switches, plan gates) | project tags |
| No experiment that has not completed | Experimentation API |
| No pending change request | change requests, per environment |
| No segment overrides in any environment | features list, per environment |
| No identity overrides in any environment (and the count is complete) | features list, per environment |
| No multivariate weights in any environment | environment feature states |
| Same on/off state and same value in every environment | features list, per environment |
| Unchanged for at least `--min-age` days (default 30) | feature state `updated_at`, version history, created date |
| For `archive`: no code reads it, here, in `--repo` checkouts, or on the default branch | `git grep` of the working tree and `origin/HEAD` |

A settled flag that no code reads is `archive`: there is nothing to delete. A name that code reads through an SDK call but Flagsmith does not have is `missing`: that code always gets the SDK default, which is worth a look, so the scan reports it and changes nothing.

## Safety around production

- **Read-only until approved.** The scan changes nothing. The agent edits code only after you name the flags.
- **Archive, never delete.** Flagsmith [still serves archived flags](https://docs.flagsmith.com/managing-flags/core-management) to SDKs, so archiving cannot change app behaviour, and `flagsmith feature update FLAG --unarchive` undoes it. Every archive prints its undo command, and the PR gets a comment listing them.
- **Archive after merge.** `archive.sh --pr` refuses while the PR is open, fetches before rechecking, and skips a flag the default branch still reads. A later scan on the cleanup branch keeps those flags for the same reason.
- **Archive only what was approved.** `archive.sh --unreferenced` takes the approved flag names and nothing else.
- **One way to write.** The agent changes Flagsmith only through `archive.sh`. Asked to skip a refusal, such as archiving before the merge, it declines and gives you the command to run yourself.
- **Recheck before every write.** `archive.sh` scans again and skips any flag whose state, overrides or history changed since the first scan.
- **Gates in code, not in prose.** `open-pr.sh` refuses to push if any reference to a removed flag is left (checked again in the commit itself), the test command fails, or HEAD has commits that are not on the base branch. It always opens a new branch and commits only the cleanup's own files: work you had modified or staged before the scan stays out of the PR.
- **No secrets handled.** The CLI keeps its token in the OS keychain; the skill never reads or prints it.

## Token efficiency

The scripts do the fetching, joining and grepping, so the agent reads a table, not API JSON. A scan of a 3-environment project is 15 CLI calls (13 of them in parallel) and three `git grep`s, takes about 2 seconds on Flagsmith Cloud, and prints about 300 tokens. SKILL.md itself is about 1.5k tokens.

Measured with Claude Code (Claude Opus 5.5) on the demo repo, same prompt, with and without the skill:

| | With the skill | Without | |
|---|---|---|---|
| Context added by the work | 16.9k tokens | 44.8k tokens | -62% |
| Output tokens | 7.5k | 17.2k | -56% |
| All tokens processed | 788k | 1,463k | -46% |
| Turns / time / cost | 21 / 104 s / $0.80 | 28 / 189 s / $1.31 | |

Both reached the right result; the run without the skill was helped by the demo README listing every answer. Method, raw numbers and how each test run changed the skill: [evals/](evals/README.md).

## How it uses the Flagsmith CLI

| Step | Command |
|---|---|
| Resolve the project from `flagsmith.json` | `flagsmith config --jq .project` |
| Environments | `flagsmith environment list --jq '[.[] \| {id, name, key: .api_key}]'` |
| State, overrides, tags, history per environment | `flagsmith api "api/v1/projects/$P/features/?environment=$E" --jq ...` |
| Last change and variant weights | `flagsmith api "api/v1/environments/$KEY/featurestates/" --jq ...` |
| Experiments still running | `flagsmith api "api/v1/environments/$KEY/experiments/" --jq ...` |
| Pending change requests | `flagsmith api "api/v1/environments/$KEY/list-change-requests/?committed=false" --jq ...` |
| Permanent and Stale tags | `flagsmith api "api/v1/projects/$P/tags/" --jq ...` |
| Archive and undo | `flagsmith feature update FLAG --archive` / `--unarchive` |

Every call uses `--no-input` (never hangs on a prompt), and every read uses `--jq` (the CLI trims the JSON before it reaches the agent). The CLI output chains with `git grep` for references, `git hash-object` for the commit baseline, and `gh pr create`, `gh pr view` and `gh pr comment` for the pull request.

## Install

Requirements: [Flagsmith CLI](https://docs.flagsmith.com/integrating-with-flagsmith/CLI) v2+, `git`, `jq`, and [`gh`](https://cli.github.com) logged in. Bash 3.2+ (the macOS default works).

```sh
# Claude Code, for one repo
mkdir -p .claude/skills && cp -R skills/flagsmith-flag-cleanup .claude/skills/
# or for every repo
cp -R skills/flagsmith-flag-cleanup ~/.claude/skills/
```

Other agents that read the Agent Skills format load the same folder from their own skills directory.

Then, in the app's repo:

```sh
flagsmith login                 # once
flagsmith init                  # binds the repo to a project (writes flagsmith.json)
```

and ask your agent to "clean up stale feature flags".

## Try it on the demo

[flagsmith-flag-cleanup-demo](https://github.com/Sher110106/flagsmith-flag-cleanup-demo) is a small Node shop with seven flags in different states.

```sh
git clone https://github.com/Sher110106/flagsmith-flag-cleanup-demo shop
demo/seed-flagsmith.sh "<your organisation>" shop   # its Flagsmith project, environments and flags
demo/reset-demo.sh shop                              # after a run: unarchive the flags, back to main
```

## Tests

`tests/run.sh` checks the scripts offline, with fake `flagsmith` and `gh` commands and throwaway repos: 68 checks covering every verdict rule, every refusal in `open-pr.sh` and `archive.sh` (`DEBUG=1` prints the reason each one gave), API errors and extra pages, paths with spaces, and regression tests for the bugs found in test runs and in an independent review.

## Limits

- References are found by name. A flag name assembled at runtime (`'flag_' + id`) is invisible to the scan; review such code by hand.
- Doc files (`.md`, `.mdx`, `.rst`, `.txt`, `.adoc`) are not counted as references.
- Other repos that read the same project count only if you pass them with `--repo PATH`; otherwise an `archive` verdict covers only this repo.
- Any list longer than one page (999 items) is refused rather than half-scanned.
- Names match case-sensitively, as Flagsmith stores them.
- Pending change requests keep a flag; a change already scheduled for a future date does not yet.

## Layout

```
skills/flagsmith-flag-cleanup/   the skill: copy this folder
  SKILL.md                       the workflow the agent follows
  references/patterns.md         SDK-specific rewrites, loaded only when needed
  scripts/scan.sh                read-only scan and verdicts
  scripts/classify.jq            the verdict rules
  scripts/refs.sh                every line that names one flag
  scripts/open-pr.sh             test-gated commit, push and PR
  scripts/archive.sh             post-merge archive with recheck
tests/                           offline tests (tests/run.sh)
evals/                           token measurements and how to rerun them
demo/                            seed and reset the demo's Flagsmith project
```

MIT licensed.
