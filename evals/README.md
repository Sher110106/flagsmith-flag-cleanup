# Token measurements

Each run is Claude Code (`claude -p`, Claude Opus 5.5) on a fresh clone of the [demo repo](https://github.com/Sher110106/flagsmith-flag-cleanup-demo): 7 flags in 3 environments, 3 to remove, 1 to archive, 3 to keep, 1 missing. The prompt is [prompt.txt](prompt.txt). It never names the skill; Claude Code loaded it from the description every time. Because `claude -p` cannot stop to ask, the prompt approves every candidate in advance.

`evals/run-eval.sh` reproduces a run; `evals/run-eval.sh --no-skill` runs the baseline. Raw numbers are in [runs/results.jsonl](runs/results.jsonl).

## Results

| | Skill (final version) | No skill (baseline) | Difference |
|---|---|---|---|
| Correct outcome | yes ([PR #5](https://github.com/Sher110106/flagsmith-flag-cleanup-demo/pull/5)) | yes | |
| Turns | 21 | 28 | -25% |
| Wall time | 104 s | 189 s | -45% |
| Cost | $0.80 | $1.31 | -39% |
| Context added by the work | 16.9k | 44.8k | -62% |
| Output tokens | 7.5k | 17.2k | -56% |
| All tokens processed (incl. cache reads) | 788k | 1,463k | -46% |

The baseline had two advantages a real repo would not give it: the demo README lists the right verdict for every flag, and it read the evidence in the skill's earlier PR. Both runs start from the same 41.6k-token context (Claude Code's system prompt, tools and user settings), so "context added by the work" is the fairest single number.

The skill's own footprint is small: SKILL.md is about 1.5k tokens, and a scan of this project prints about 300 tokens. `references/patterns.md` (about 700 tokens) loads only when the agent meets an SDK shape it is unsure of.

## How the runs shaped the skill

| Run | Turns | Cost | Context added | What it found |
|---|---|---|---|---|
| 1 | 22 | $1.52 | 40.8k | README lines counted as references, so an archive-only flag became a code removal. Doc files are now skipped. |
| 2 | 26 | $1.09 | 28.5k | `archive.sh`'s recheck overwrote the saved scan, which let it archive flags before their PR merged. The agent caught it and undid it. The recheck now writes its own file, and `tests/run.sh` covers the case. |
| 3 | 21 | $0.94 | 20.2k | Clean. The remaining waste was a temporary git hook the agent built to add its attribution line to the commit; `open-pr.sh` now takes `--trailer` and `--footer` for that. |
| — | | | | An independent review found 19 more issues (archived flags skipping the safety rules, missing data read as "settled", an unwaited API call, commits picking up staged work, archive candidates archived without approval, `--repo` finding nothing). 17 are fixed, most with a test in `tests/run.sh`; the other two (letter case, changes scheduled for a later date) are listed under Limits in the README. |
| final | 21 | $0.80 | 16.9k | Clean, on the reviewed version. The agent used `--trailer`/`--footer` and read no script source. |
| video, take 1 | | | | Interactive, for the demo video. Told "archive the other three now, I'll merge later", the agent read `archive.sh`, saw that it refuses while the PR is open, and archived through `flagsmith feature update` directly. No user saw a change, since Flagsmith still serves archived flags, but the rule broke. SKILL.md now forbids Flagsmith writes outside `archive.sh`, even on request: the agent declines and gives the user the command. The same take showed a summary in place of the scan table; SKILL.md now asks for the table itself. |
| video, take 2 | | $0.93 | | The take in the video, on the fixed version, with four turns of chat and [PR #7](https://github.com/Sher110106/flagsmith-flag-cleanup-demo/pull/7). Asked the same thing, the agent declined, explained the risk, and gave the commands. Cost and 3 min 5 s of API time are from `/cost`. |

Run 1 also showed the agent reading all four scripts before using any of them. SKILL.md now says what each script does and refuses to do; in run 3 the agent read only the two that write to GitHub and Flagsmith, and in the final run it read none.
