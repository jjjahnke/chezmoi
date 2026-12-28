# Work Order, runner calls 1: the harness records its commits and pull request, and reads its criteria from the base

**For:** `nightly-loop.sh` (isolated mode). **Repo:** the chezmoi source, looped from its own clone
`~/TORMENTA/chezmoi-loop`, with `LOOP_BASE=origin/runner-calls-1-order`. **Engine:** `claude-ds`.
**Status:** ready, 2026-12-27. Not reviewed by a second reader before launch.
**Read first:** `bin/executable_nightly-loop.sh` end to end, then `tests/nightly-loop-test.sh`
(`setup`, the stub engine's modes, `run`, `run_order`, `has`, `lacks`, the stand-in `gh` of case
`cardbody`). The decision is `decisions/loop-outcomes.md` in the sopori-cluster repo; everything
you need from it is restated here.

**Why.** The recorder (`loop_run.py`) learned two new events, `commit` and `pr`, and a second
script, `outcomes.py`, follows each run to its pull request. Nothing calls them, so no run says
which commits were the loop's and which were review's. This order makes the harness call them.
It also closes a hole found in review: the criteria check reads the order from the working tree,
so an agent that deletes a numbered line under `## Done criteria` lowers the count it is held to.

Four items, each small. **Done means `make validate` ends `ALL PASS (0 pending)` with every case
named below in it, and no existing case changed.**

## What this order is NOT

- No new terminal state or exit code. No change to `BUILD_PROMPT`, `ALLOWED`, the engine call,
  how the gate is run, the card, or any existing log line.
- Bookkeeping never breaks a run: none of the new calls can change the exit code, stop the push,
  or stop the pull request, whatever they print or return.
- The agent is not told about any of this.
- You may only add to `tests/nightly-loop-test.sh` (new stub modes, helpers and cases). You never
  change or remove a case. You touch no file but that one and `bin/executable_nightly-loop.sh`.
- It must run under `/bin/bash` 3.2 (macOS): no associative arrays, no `mapfile`, no `${var^^}`.

## What the recorder takes

`record` in the harness already runs `python3 "$LOOP_RUN" <event> --run <run> --repo <repo> ...`
and does nothing when `$LOOP_RUN` names no file. The new forms:

```
python3 "$LOOP_RUN" commit --run R --repo P --iteration N --sha <full 40-char sha>
python3 "$LOOP_RUN" pr     --run R --repo P --url https://github.com/<owner>/<name>/pull/<n>
python3 "$LOOP_RUN" push                       (no other arguments; pushes the totals again)
python3 "$LOOP_OUTCOMES" --repo P              (reads GitHub for this repo's runs; may take seconds)
```

`outcomes.py` exits 0, 1 (no ledger) or 3 (a GitHub call failed); all three are fine to ignore.

## Item 1: record each commit

Right after the harness's own `git commit` succeeds in the main loop, call
`record commit --iteration "$i" --sha "$(git rev-parse HEAD)"`. Only that commit: never one the
agent made, never when nothing was committed.

## Item 2: record the pull request

`gh pr create` prints the pull request's URL on stdout. Keep printing what it prints into the
log as today, and when it succeeds and its output holds a line matching
`^https://github\.com/[^/]+/[^/]+/pull/[0-9]+$`, call `record pr --url <that line>` (the last such
line). When `gh` fails, or prints no such line, nothing is recorded and the run ends as it does
today. `LOOP_NO_PR` and "no commits produced" record nothing.

## Item 3: read the outcomes at the end

New knob `LOOP_OUTCOMES`, default `$(dirname "$LOOP_RUN")/outcomes.py`, documented beside
`LOOP_RUN`. At the very end of `finish`, after the pull request step and just before `exit`:
when `$LOOP_RUN` and `$LOOP_OUTCOMES` both name files, run
`python3 "$LOOP_OUTCOMES" --repo "$LOOP_REPO"` and then `python3 "$LOOP_RUN" push`, each with
`|| true`, each for every terminal state including `LOOP_NO_PR` runs. Before them print one line,
`=== outcomes: reading ===`, so a reader of the log knows why the run has not exited yet. When
either file is missing, neither is run and the line is not printed. The `preflight` exit path is
not changed.

## Item 4: the criteria check reads the order from the base

`criteria_read` opens `$ORDER` from the working tree. Make it read the order as the base had it,
the way `card_order` already does: `git show "$BASE_SHA:$ORDER"`, falling back to the file only
when git cannot show it. Nothing else about the check changes.

## Tests

The test file exports `LOOP_RUN` as a path that does not exist, so no test records into the real
ledger. Keep that. For the new cases write a stand-in recorder and a stand-in outcomes script
into `$T` (each appends its name and its arguments, one line per call, to one shared file, so
order between them can be checked) and pass them with `LOOP_RUN=` and `LOOP_OUTCOMES=` in a
case's `extra`. The stand-in outcomes script exits with `$STUB_OUTCOMES_RC` (default 0).

Named cases, all must be in the output and PASS:

1. `reccommit`: a `done` run (two commits). The shared file holds exactly two `commit` calls,
   with `--iteration 1` then `--iteration 2`, and their `--sha` values are, in order, the two
   commits on the branch (`git rev-list --reverse <base>..HEAD`), full length.
2. `reccommitnone`: a `blocked` run. No `commit` call.
3. `recpr`: a `done` run with a stand-in `gh` that prints a first line of other text and then
   `https://github.com/someone/thing/pull/12`. Exactly one `pr` call, with
   `--url https://github.com/someone/thing/pull/12`; exit 0.
4. `recprfail`: the same with a `gh` that exits 1. No `pr` call; exit 0; two commits.
5. `recprnourl`: a `gh` that exits 0 and prints no URL. No `pr` call; exit 0.
6. `recnopr`: `LOOP_NO_PR=1`. No `pr` call.
7. `recoutcomes`: a `done` run with `LOOP_NO_PR=1`. The outcomes stand-in is called exactly once,
   with exactly `--repo repo` (the throwaway repo's folder name); it comes after the recorder's
   `end` call and before the recorder's `push` call; `push` is called exactly once and last; the
   log has `=== outcomes: reading ===` exactly once, after `=== LOOP_RESULT:`.
8. `recoutcomes3`: the same with `STUB_OUTCOMES_RC=3`. Exit 0 and two commits, and `push` is
   still called.
9. `recoutcomesblk`: a `blocked` run. Outcomes and `push` are still called; exit 2.
10. `recoutcomesoff`: `LOOP_RUN` names the stand-in recorder and `LOOP_OUTCOMES` names no file.
    No outcomes call, no `push` call, no `=== outcomes: reading ===` line.
11. `critbase`: a new stub mode in which the agent rewrites `order.md` so `## Done criteria` has
    one numbered line, and writes a DONE table with one row, on every turn. The run is held to
    the base's two criteria: the log has `=== criteria: 1 rows for 2 criteria ===` and the run
    does not exit 0.

## Done criteria

1. `make validate` exits 0 and its output ends `ALL PASS (0 pending)`.
2. Each of the 11 named cases prints at least one line and every line it prints says PASS.
3. `git diff origin/runner-calls-1-order -- tests/nightly-loop-test.sh` shows no removed line.
4. `git diff --name-only origin/runner-calls-1-order` lists only
   `bin/executable_nightly-loop.sh` and `tests/nightly-loop-test.sh`.
5. `/bin/bash -n bin/executable_nightly-loop.sh` exits 0.

## Undo

Revert the merge and run `chezmoi apply ~/bin/nightly-loop.sh`. The ledger keeps any `commit` and
`pr` events already written; older readers ignore them.

## After the loop (by hand, not the loop's work)

Review by running it, then `chezmoi diff` read alone, `chezmoi apply ~/bin/nightly-loop.sh`, and
watch the first real run on another repo: its ledger gains `commit` and `pr` events and
`~/.local/share/loop-runs/outcomes.jsonl` appears.

## Review (Claude, 2026-12-27)

One iteration on `claude-ds`, 80,636 tokens. Gate PASS, 5 of 5 criteria, all 11 named cases, no
test line removed. The first run on the card harness: its log and its pull request open with
the card. Merged as PR 3.

Checked by running it: five mutations of the new code in scratch copies, each turned red by a
named case (`reccommit`, `recprfail`, `critbase`, `recoutcomes`, `recoutcomes3`).

Findings, fixed in the review commit:

1. **An order with no `## Done criteria` heading could never end done.** Rewriting how the order
   is read, the loop dropped the line that makes such an order one criterion. The check then
   crashed, and a finished run on an older order ended `error` (exit 5). No case covered an
   order without the heading, so the gate was green. Case `critnohead` fails on the loop's
   version and passes now.
2. A signal while the outcomes were being read ran `finish` a second time and would have
   recorded a second end, as `cancelled`, for a run already reported. The trap now exits with
   the result the run has. Not tested: the stub test has no way to signal at that point.
