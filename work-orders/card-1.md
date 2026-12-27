# Work Order, card 1: the pull request opens with a card

**For:** `nightly-loop.sh` (isolated mode). **Repo:** the chezmoi source, looped from its own clone
`~/TORMENTA/chezmoi-loop`, with `LOOP_BASE=origin/card-1-order`. **Engine:** `claude-ds`.
**Status:** ready, 2026-12-27. Not reviewed by a second reader before launch.
**Read first:** `bin/executable_nightly-loop.sh` end to end, then `tests/nightly-loop-test.sh`
(how a case is run and what `has`, `lacks` and `run` do). The decision is
`decisions/loop-outcomes.md` in the sopori-cluster repo ("Order card-1"); everything you need
from it is restated here.

**Why.** A loop's draft pull request opens with the gate files, the order's path and the status
file. To judge the change, a reader has to open the order and the diff. This order makes the
harness put a short card first: why the change exists, what the harness measured, how to undo
it, and how big it is. The harness builds every line from things it already holds. No model
writes any of it.

One item. **Done means `make validate` ends `ALL PASS (0 pending)` with every case named below
in it, and no existing case changed.**

## What this order is NOT

- No new terminal state, exit code or environment knob. No change to `BUILD_PROMPT`, `ALLOWED`,
  the engine call, the `record` calls, `loop-train.sh`, how the gate is run, timed or counted, or
  the criteria check's behaviour.
- The agent is not told about the card and writes none of it.
- Nothing is refused or blocked because of what a card says. `NOT STATED` is a line, not a
  failure.
- No existing log line changes. The watcher and the train runner read `=== LOOP_RESULT:` and
  `=== gate files touched:` as they are.

## LOOP_CONSTRAINT

Edit only `bin/executable_nightly-loop.sh` and `tests/nightly-loop-test.sh`. In the test file,
only add: new cases, new helpers and new stub modes. No existing case, helper or assertion
changes or goes away. The one sentence in its header, "A loop never edits this file.", becomes
"A loop adds cases and never changes or removes one." The harness must keep running under
macOS's `/bin/bash` (3.2: no associative arrays, no `mapfile`, no `${var,,}`); the `python3`
already used for parsing may be used. Keep the file's commenting style: say why.

## 1. The card

In `finish`, for every terminal state, after the `=== gate files touched:` line and before the
`=== LOOP_RESULT:` line, print:

    === card ===
    ## <title>
    Why: <why>
    Proof: criteria: <criteria>; tests: <tests>
    Undo: <undo>
    Size: files <F>, lines +<A> -<D>; gate files touched: <list or none>
    Result: <state>; <N> iterations; <T> tokens; engine <E>
    Review: (the reviewer fills this in before merging)
    === card end ===

Each of the seven lines between the markers is one line, however long its source.

- **`<title>`** is the order's first line without its leading `# `. When the first line does not
  start `# `, it is the order file's name without `.md`.
- **`<why>`** is the first of these that the order has:
  1. The first paragraph under a `## Why` heading.
  2. Before the order's first `## ` line, the first paragraph that starts `**Why.**` or
     `**Why:**`, without that label.
  3. Before the order's first `## ` line, and after the title line, the first paragraph that does
     not start with a bold label ending in a colon (`**For:**`, `**Status:**`,
     `**Read first:**`: the regular expression `^\*\*[^*]*:\*\*`).
  4. `NOT STATED`.

  A paragraph is a run of non-empty lines. Its lines are joined with single spaces. When the
  result is longer than 300 characters it is cut at the last space at or before character 297 and
  `...` is added.
- **`<criteria>`** is `P pass, F fail, U unresolved of C`, from the last time the criteria table
  was read in this run (the numbers the `=== criteria:` line printed, and C the order's criteria
  count). When no table was read in this run, it is `not checked`.
- **`<tests>`** is `passed BP -> AP, not run BN -> AN`: the baseline gate's counts, then the
  accepted counts at the end. When the baseline read none or nothing was ever accepted, it is
  `none read`.
- **`<undo>`** is the non-empty lines under the order's `## Undo` heading, up to the next `## `
  line or the end of the file, joined with single spaces. Without the heading, or with nothing
  under it, it is `NOT STATED`.
- **`F`, `A`, `D`** are the files changed and the lines added and removed between `$BASE_SHA` and
  `HEAD` (committed work only, as the gate files line is). A binary file counts as a file and adds
  no lines. With no commits: `files 0, lines +0 -0`. The list after it is the same list the
  `=== gate files touched:` line prints.
- **`<state>`** is the terminal state. **`N`** is the iteration the run ended on (0 when it never
  started one). **`T`** is the counted tokens, with commas, as the `LOOP_RESULT` line shows them.
  **`E`** is the engine's name without any directory.

**The pull request body** becomes the seven card lines (not the two marker lines), one empty
line, and then today's body exactly as it is. The title does not change.

## Tests

Added to `tests/nightly-loop-test.sh`, each named as below. A case that needs a different order
writes its own `order.md` into the throwaway repo and commits and pushes it before the run, the
way the gate-kill case changes the `Makefile`.

- `cardstock`: the stock order, stub mode `done`. The log holds, in this order and each exactly
  once: `=== card ===`, `## Order`, `Why: Append a line to out.txt`,
  `Proof: criteria: 2 pass, 0 fail, 0 unresolved of 2; tests: none read`, `Undo: NOT STATED`,
  `Size: files 1, lines +2 -0; gate files touched: none`,
  `Result: done; 2 iterations; 2,200 tokens; engine stub-engine`,
  `Review: (the reviewer fills this in before merging)`, `=== card end ===`.
- `cardplace`: in that same log, the `=== card ===` line comes after `=== gate files touched:` and
  `=== card end ===` comes before `=== LOOP_RESULT:`.
- `cardwhysec`: an order with a plain paragraph after its title and a `## Why` section. The card
  uses the section's first paragraph.
- `cardwhybold`: an order whose text before its first `## ` is a `**For:**` block, an empty line,
  then `**Why.** Because of this.` The card says `Why: Because of this.`
- `cardwhyhdr`: a `**For:**` block of two lines, an empty line, then a plain two-line paragraph.
  The card's `Why:` is that paragraph on one line.
- `cardwhynone`: only a `**For:**` block before the first `## `. The card says `Why: NOT STATED`.
- `cardwhylong`: a 400 character paragraph of words. The `Why:` text is at most 300 characters,
  ends `...`, and is cut at a space.
- `cardundo`: an order with `## Undo`, two lines of text under it, then another `## ` section.
  The card's `Undo:` is the two lines joined by one space, and nothing of the next section.
- `cardcounts`: stub mode `countsup` with a baseline of `3 passed in 0.10s`. The card says
  `tests: passed 3 -> 5, not run 0 -> 0`.
- `cardblocked`: stub mode `blocked`. `Proof: criteria: not checked; tests: none read`,
  `Size: files 0, lines +0 -0; gate files touched: none`, and a line starting `Result: blocked; `.
- `cardunres`: stub mode `unresolved`. The card says
  `criteria: 1 pass, 0 fail, 1 unresolved of 2` and its result line starts `Result: decide; `.
- `cardgate`: stub mode `gatefile`. The card's size line ends
  `gate files touched: Makefile sub/conftest.py`.
- `cardbody`: a run with `LOOP_NO_PR` unset and a stand-in `gh` first on `PATH` that writes its
  arguments to a file and exits 0. The body it was given starts with the seven card lines, then an
  empty line, then the line `Gate files touched: none`. The title it was given is
  `loop: order [done]`.

## Done criteria

1. `make validate` exits 0 and its last line is `ALL PASS (0 pending)`. The harness runs it; if
   this session cannot, say so and leave the verdict to the harness.
2. Every case named above is in the test's output under that name with `PASS`.
3. `git diff origin/card-1-order -- tests/nightly-loop-test.sh` removes no line except the one
   header sentence this order replaces.
4. `git diff --name-only origin/card-1-order` lists only `bin/executable_nightly-loop.sh` and
   `tests/nightly-loop-test.sh`.
5. `bash -n bin/executable_nightly-loop.sh` under `/bin/bash` reports nothing.

## Undo

Revert the merge, then `chezmoi apply ~/bin/nightly-loop.sh`. Nothing else to clean: the card is
text in a log and in a pull request body, and no reader depends on it.

## After the loop (operator, not the loop)

1. Review by running it: the stub test, then four or five mutations of the card code in scratch
   worktrees, each of which a named case must turn red.
2. Read `chezmoi diff` alone, then `chezmoi apply ~/bin/nightly-loop.sh`. The first real run on
   another repo after that is watched end to end, per the runbook's checklist.
3. Then the runner's calls for order outcomes-1 by hand (`record commit`, `record pr`,
   `outcomes.py`), which touch the same `finish`.

## Review (Claude, 2026-12-27)

One iteration on `claude-ds`, 80,260 tokens. Gate PASS, `ALL PASS (0 pending)`; 5 of 5 criteria;
all 13 named cases exist and no earlier case changed (the test file's diff removes only the one
header sentence the order replaces). Merged as PR 2. Not applied to `~/bin`.

Checked by running it:

- The loop's order parser, lifted out and run over the 299 distinct work orders in the clones:
  it never failed, found a why in 286, and found an undo in 2 (this order and outcomes-1).
- Eight mutations of the card code in scratch checkouts, with an unmutated control: each was
  turned red by a named case (`cardwhysec`, `cardwhylong`, `cardundo`, `cardbody`, `cardcounts`,
  `cardplace`, `cardbase`, `cardstock`).

Findings, all fixed in the review commit:

1. **A card that failed took the run's result with it.** `finish` runs under `set -e`, and the
   card was built by a plain assignment. With the card forced to fail, every terminal state
   exited 1: `done` wanted 0, `blocked` 2, `decide` 3, `exhausted` 4, `error` 5. Now a card that
   cannot be built is one line saying so, and the result line, the push and the exit code are as
   before. Shown by forcing the failure in both versions.
2. **The card read the order from the working tree.** An agent can edit the order's file during
   a run, and its words would have appeared as the operator's Why and Undo. The card now reads
   the order as the base had it. Case `cardbase`.
3. `### Why` (the photovault orders' heading) was not read as the why section, and an order
   opening with a `---` rule gave `Why: ---`. Cases `cardwhyh3`, `cardwhyrule`.

Not fixed here, because this order may not change the criteria check: `criteria_read` also reads
the order from the working tree, so an agent that removes a numbered line under `## Done
criteria` lowers the count it is held to. Recorded as open in the decision.
