---
name: flagsmith-flag-cleanup
description: Remove stale Flagsmith feature flags end to end with the Flagsmith CLI. Finds settled flags (same state in every environment, no overrides, unchanged for N days), deletes the dead code path and its tests, opens a pull request, and archives the flags once it merges. Use when asked to clean up, remove or retire feature flags, pay down flag debt, or find stale or unused Flagsmith flags.
license: MIT
compatibility: Needs the Flagsmith CLI v2+, git, jq, and gh logged in to the repo's host. Works with Flagsmith Cloud and self-hosted.
metadata:
  version: "1.0.1"
---

# Flagsmith flag cleanup

A flag is **settled** when Flagsmith serves it the same way to everyone: same on/off state and value in every environment, no segment or identity overrides, no variant weights, no running experiment, no permanent tag, and unchanged for the minimum age. The code a settled flag selects today is the **kept path**; the code it can no longer reach is the **dead path**. This skill deletes dead paths, then archives the flags.

Run the scripts in `scripts/` (next to this file) from the root of the app's repository. This file documents everything they do and what they refuse to do, so run them as described here; their output is already trimmed to what you need. Everything you read stays in context for the rest of the run, so read source files only around the lines `refs.sh` points to.

## Guardrails

- Read-only until the user approves the plan in step 2: no edits, no Flagsmith writes.
- Archive flags; deleting stays a human decision. Archived flags are still served to SDKs, so archiving cannot change app behaviour, and `flagsmith feature update FLAG --unarchive` restores one.
- A flag with code is archived only after its pull request is merged.
- Write to Flagsmith only through `scripts/archive.sh`. Never run `flagsmith feature update`, `flagsmith flag update` or a writing `flagsmith api` call yourself, even when the user asks. If the user asks for a write the script refuses, such as archiving before the merge, decline, say why, and give them the command to run themselves if they still want it.
- A `keep` verdict stands for this run. Report its reason; leave the flag and its code alone.
- Credentials stay in the OS keychain where `flagsmith login` put them.

## 1. Scan

Start on the repo's default branch, up to date with origin. Run `scripts/scan.sh`. Options: `--min-age DAYS` (default 30), and `--repo PATH` for each other checkout that reads the same Flagsmith project.

- "not logged in": ask the user to run `flagsmith login`, then rerun.
- "no project": run `flagsmith project list`, ask which one, `export FLAGSMITH_PROJECT=<id>`, rerun.

Done when the table prints. Paste it into your reply unchanged, in a code block, before you ask anything; a summary is not enough.

## 2. Plan and approval

Verdicts: `remove` (delete the dead path, then archive after merge), `archive` (no code references; archive only), `keep` (reason in WHY), `missing` (code reads a name Flagsmith does not have, so it always gets the SDK default; report it, change nothing).

An `archive` verdict covers only the scanned repos. Ask whether other services read this project before archiving those flags.

Ask which flags to clean up. Done when the user names flags or says all; a question back is not approval.

## 3. Remove the dead path, one flag at a time

For each approved `remove` flag:

1. `scripts/refs.sh FLAG` prints every line that names it.
2. Read about 20 lines around each reference, not whole files, then edit:
   - A check of the flag becomes the kept path, inline. Delete the dead path.
   - A value read becomes the flag's value as a literal, whether KEEP is on or off. The table shortens long values; take the exact one from `jq '.flags[] | select(.name == "FLAG") | .value' .flag-cleanup/scan.json`.
   - Delete what only the dead path used: functions, imports, constants, fallbacks.
   - Tests: delete tests of the dead path; in tests of the kept path, drop the flag setup.
   - A constant that holds the name (`const NEW_FLOW = 'new_flow'`): its uses are references too.
3. Run `scripts/refs.sh FLAG` again. Done when it prints nothing.

SDK-specific shapes (React hooks, Go error returns, Python, Java): [references/patterns.md](references/patterns.md).

## 4. Test

Find the test command in the repo (`package.json` scripts, `Makefile`, `pyproject.toml`, `go.mod`, CI config) and run it. If a removal breaks a test, fix it, or undo your edits for that flag and drop it from the plan. Undo by editing the lines back: files listed in `.flag-cleanup/baseline.txt` also hold the user's earlier uncommitted work, which a checkout would erase. Done when the tests pass, or you have confirmed the repo has none.

## 5. Open the pull request

`scripts/open-pr.sh --test "TEST COMMAND" FLAG...` with the `remove` flags (`--test none` only when the repo has no tests). Lines your own instructions add to commits or PRs go in `--trailer LINE` (repeatable, commit message) and `--footer TEXT` (PR body). It refuses if a flag is still referenced, the tests fail, or HEAD has commits that are not on the base branch; otherwise it commits only the cleanup's changes to a new branch, checks that commit for leftover references, pushes, opens the PR with the evidence and the archive commands, and prints the URL. Done when the URL prints.

## 6. Archive

Each run is a dry run first; show its output, then repeat it with `--apply`. The script re-scans and skips any flag that changed in Flagsmith since the scan.

- `archive` flags: `scripts/archive.sh --unreferenced FLAG...`, naming only the flags the user approved in step 2.
- `remove` flags: ask the user to tell you when the PR is merged, then `scripts/archive.sh --pr URL`. It refuses while the PR is open, and skips a flag the default branch still reads. If the session ends first, the PR body holds the commands.

Done when every approved flag is archived, skipped with a reason, or waiting on its merge.

## 7. Report

At most eight lines: the PR URL, each removed flag and its kept path, the diff size, flags archived, flags waiting on the merge, the undo command, and how many flags were kept and why.

If the user asks why a flag got its verdict, query the evidence instead of re-scanning: `jq '.flags[] | select(.name == "FLAG")' .flag-cleanup/scan.json`.
