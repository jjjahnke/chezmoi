#!/usr/bin/env bash
# Unattended dev loop: execute a written work order against a repo.
# The HARNESS owns the gate: after each bounded agent turn it runs
# `make validate` itself, commits the working tree only on green, and on
# red resumes the SAME session with the compacted failure tail. Fresh
# session per increment (re-reads the order), warm session per fix.
# Branch-only. Default: push + draft PR at the end.
#
# Terminal states (exit code): every run ends in exactly one, printed as
# "=== LOOP_RESULT: <state>" and, when the harness decided it, written to
# LOOP_STATUS.md so the train runner and the PR body can read it.
#   done       0   agent wrote STATUS: DONE and the gate is green
#   blocked    2   agent wrote STATUS: BLOCKED (a well-argued one is a success)
#   decide     3   agent wrote STATUS: DECIDE: it can continue but a human must choose
#   exhausted  4   iterations or the token ceiling ran out before DONE
#   error      5   the harness or engine failed (gate timeout, engine crash)
#   cancelled  130 SIGINT/SIGTERM
#   (1 = usage or preflight failure: red baseline, missing order)
# Env knobs (for the train runner):
#   LOOP_BASE         - ref to branch from (default origin/main)
#   LOOP_NO_PR        - if set, skip push/PR (the caller integrates the branch)
#   LOOP_ENGINE       - the claude CLI that grinds the loop (default claude-ds = DeepSeek; claude-kimi = Kimi K2.7).
#                       Set LOOP_ENGINE=claude to run on frontier Claude instead.
#   LOOP_MAX_TOKENS   - per-run token ceiling across all turns (default 5000000), counting
#                       input, cache writes and output. Cache READS are reported, not counted.
#   LOOP_GATE_TIMEOUT - seconds before a gate is killed (default 3600)
#
# The record of a run: ~/loop-logs/<date>-<order>.log holds each turn's last
# message, its tokens and session id, and every gate verdict. The work itself
# (every read, edit, test run and dead end) is the session transcript, copied
# after each turn to ~/loop-logs/<date>-<order>/<session>.jsonl.
# Usage: nightly-loop.sh <repo-path> <work-order-file> [max-iterations]
set -euo pipefail
REPO="${1:?usage: nightly-loop.sh <repo> <work-order> [iters]}"
ORDER="${2:?usage: nightly-loop.sh <repo> <work-order> [iters]}"
ITERS="${3:-8}"
BASE="${LOOP_BASE:-origin/main}"
ENGINE="${LOOP_ENGINE:-claude-ds}"
MAX_TOKENS="${LOOP_MAX_TOKENS:-5000000}"

# No git add/commit: the harness commits. The agent may self-check with
# make validate, but the authoritative gate run is the harness's.
# `Bash(make validate)` was an EXACT pattern until 2026-09-25, so the agent could run
# it bare and nothing else: a redirect or a pipe matched no rule and was refused
# outright under acceptEdits. Six of the eight iterations of phase-1e could not run
# the gate at all and argued their reds from source instead, which is the one thing
# the orders' "prove the red by running it" rule exists to stop.
#
# The fix is the trailing wildcard and the two read-only targets the loop kept
# reaching for, NOT a broad `make:*`: this Makefile also holds `push`, which pushes
# images to the registry, and `clean`. The agent still has NO mutating git verb at
# all, which is the property that matters: it cannot add, commit, checkout, reset,
# stash, branch or push, so the harness stays the only thing that writes history and
# a bad turn costs the working tree and nothing else. `git grep` is read-only and is
# how a red gets argued when a revert would be the corruption risk.
ALLOWED="Edit,Write,Read,Glob,Grep,Bash(make validate*),Bash(make test*),Bash(make lint*),Bash(make typecheck*),Bash(make openapi*),Bash(git status*),Bash(git diff*),Bash(git log*),Bash(git grep*)"

LOGDIR="$HOME/loop-logs"; mkdir -p "$LOGDIR"
# Named once, so a run that crosses midnight keeps one log and one transcript dir.
RUN_NAME="$(date +%Y%m%d)-$(basename "$ORDER" .md)"
RUN_DIR="$LOGDIR/$RUN_NAME"
exec > >(tee -a "$LOGDIR/$RUN_NAME.log") 2>&1

cd "$REPO"
git fetch origin
BRANCH="loop/$(date +%Y%m%d)-$(basename "$ORDER" .md)"
# Pin the starting point as a SHA before moving any refs. Resuming a run with
# LOOP_BASE set to the loop branch itself makes BASE and BRANCH the same ref, so
# checkout -B drags BASE along with HEAD and the end-of-run "did we produce
# commits" test compares the branch against itself and always says no. That ate
# the push and PR of a completed run on 2026-09-12.
BASE_SHA=$(git rev-parse --verify "$BASE")
git checkout -B "$BRANCH" "$BASE_SHA"

# The order has to exist in the tree the agent is about to work in. Push an order
# to main, point LOOP_BASE at a branch created before it, and the agent has
# nothing to read: on 2026-09-12 one inferred the job from repo state, saw a green
# gate, wrote STATUS: DONE and burned a run. Refuse instead of improvising.
if [ ! -f "$ORDER" ]; then
  echo "=== work order '$ORDER' does not exist on base $BASE ($BASE_SHA)."
  echo "=== Put the order on that base (cherry-pick it, or branch from one that has it) and rerun."
  exit 1
fi

# Status/summary files are loop plumbing, never part of the deliverable.
for f in LOOP_STATUS.md LOOP_MSG.md; do
  grep -qxF "$f" .git/info/exclude 2>/dev/null || echo "$f" >> .git/info/exclude
done
rm -f LOOP_STATUS.md LOOP_MSG.md

GATE_OUT=$(mktemp); TURN_OUT=$(mktemp); trap 'rm -f "$GATE_OUT" "$TURN_OUT" "$TURN_OUT.tokens"' EXIT

# ---- the record ------------------------------------------------------------
# The log is not the work. A turn's reads, edits, test runs and dead ends live only
# in its session transcript, which Claude Code deletes after 30 days
# (cleanupPeriodDays) and which the weekly transcript review deliberately skips for
# loops. On 2026-09-13 the docs2data-loop project dir held 58 transcripts, the oldest
# from Sep 8, for a project that had been looping since June: everything earlier was
# gone. So each turn's transcript is copied beside the log, under the run's name,
# where nothing cleans it up. A copy that fails is a line in the log, never a failed
# run: bookkeeping must not break the loop.
TRANSCRIPTS="${CLAUDE_CONFIG_DIR:-$HOME/.claude}/projects"
keep_transcript() {
  local sid="$1" src
  [ -n "$sid" ] || return 0
  src=$(find "$TRANSCRIPTS" -mindepth 2 -maxdepth 2 -name "$sid.jsonl" -print 2>/dev/null | head -1 || true)
  if [ -z "$src" ]; then
    echo "=== transcript: none found for session $sid under $TRANSCRIPTS ==="
    return 0
  fi
  if mkdir -p "$RUN_DIR" && cp "$src" "$RUN_DIR/$sid.jsonl"; then
    # Subagent transcripts, when the engine spawned any, sit in a dir named for the session.
    if [ -d "${src%.jsonl}" ]; then cp -R "${src%.jsonl}" "$RUN_DIR/" 2>/dev/null || true; fi
    echo "=== transcript: $RUN_DIR/$sid.jsonl ==="
  else
    echo "=== transcript: could not copy $src ==="
  fi
  return 0
}

# ---- terminal states -------------------------------------------------------
# One exit path. The agent's own STATUS line decides done/blocked/decide; the
# harness decides exhausted/error/cancelled. TOKENS is the running total across
# every turn of this run.
TOKENS=0; CACHE_READS=0; SID=""
# Each step of the run is also recorded by loop_run.py (sopori-cluster decisions/loop-runs.md):
# a ledger in ~/.local/share/loop-runs/ and the Pushgateway, so a run is visible without its log.
# A deployed copy, not a checkout a loop could be editing. Bookkeeping never breaks a run.
LOOP_RUN="${LOOP_RUN:-$HOME/.local/bin/loop_run.py}"
# outcomes.py follows each run to its pull request and lives beside loop_run.py;
# LOOP_OUTCOMES overrides it. Read at the end of a run only when both are files.
LOOP_OUTCOMES="${LOOP_OUTCOMES:-$(dirname "$LOOP_RUN")/outcomes.py}"
LOOP_REPO="$(basename "$(pwd)")"
record() {
  [ -f "$LOOP_RUN" ] || return 0
  python3 "$LOOP_RUN" "$1" --run "$RUN_NAME" --repo "$LOOP_REPO" "${@:2}" || true
}
# 10216906 is unreadable at a glance; 10,216,906 is not. Pure bash, so the commas
# do not depend on a locale that cron and launchd may not set.
commas() {
  local s="$1" out=""
  while [ ${#s} -gt 3 ]; do out=",${s: -3}$out"; s="${s:0:${#s}-3}"; done
  echo "$s$out"
}
# ---- gate files touched ----------------------------------------------------
# The counts ratchet cannot see a test weakened rather than skipped: an agent may
# edit a Makefile, a conftest or a pytest config and every count can stay the same.
# decisions/loop-checks.md (order loop-checks-1) makes the harness report such a
# change and never block it: the edit may be legitimate, but a human reviewing the
# draft PR should see it in the first line rather than have to read the diff for it.
# The basename decides, so `sub/conftest.py` counts however deep it sits.
GATE_FILES_DEFINING="Makefile conftest.py pytest.ini setup.cfg tox.ini .coveragerc mypy.ini ruff.toml pyproject.toml package.json"
gate_files_touched() {
  local list
  # Only committed work is claimed: an uncommitted name in the line would point at
  # something the PR body cannot show. Renames and new files already come out as one
  # name each, and the sort is LC_ALL=C because the test reads the order as bytes.
  list=$(git diff --name-only "$BASE_SHA" HEAD 2>/dev/null \
    | awk -v names="$GATE_FILES_DEFINING" '
        BEGIN { n = split(names, a, " "); for (i = 1; i <= n; i++) keep[a[i]] = 1 }
        { p = $0; sub(/.*\//, "", p); if (p in keep) print $0 }' \
    | LC_ALL=C sort | paste -sd' ' -)
  echo "${list:-none}"
}

# ---- the card --------------------------------------------------------------
# A draft PR opens with the gate files, the order's path and the status file: to
# judge a change a reader has to open the order and the diff. decisions/loop-outcomes.md
# (order card-1) puts a short card first: why the change exists, what the harness
# measured, how to undo it and how big it is. Every line is built from what the
# harness already holds; no model writes it, and nothing is refused because of it.
card_order() {
  python3 - "$ORDER" "${BASE_SHA:-}" <<'PY'
import os, re, subprocess, sys
path, base = sys.argv[1], sys.argv[2]
# The order as the base had it, not as the working tree has it at the end: the agent
# can edit the order's file during the run, and the card's Why and Undo are the
# operator's words (review fix 2026-12-27; the loop's version read the working tree).
# The file is the fallback when git cannot show it (an order outside the repo).
lines = None
if base:
    try:
        shown = subprocess.run(["git", "show", base + ":" + path], capture_output=True)
        if shown.returncode == 0:
            lines = shown.stdout.decode("utf-8", "replace").splitlines()
    except OSError:
        pass
if lines is None:
    try:
        lines = open(path, errors="replace").read().splitlines()
    except OSError:
        lines = []

def paragraphs(seq):
    out, cur = [], []
    for line in seq:
        if line.strip():
            cur.append(line.strip())
        elif cur:
            out.append(" ".join(cur)); cur = []
    if cur:
        out.append(" ".join(cur))
    return out

def section(name, also_h3=False):
    # Lines under '## <name>' up to the next '## ' line, or None without the heading.
    heads = ("## " + name, "### " + name) if also_h3 else ("## " + name,)
    for idx, line in enumerate(lines):
        if line.rstrip() in heads:
            out = []
            for later in lines[idx + 1:]:
                if later.startswith("## "):
                    break
                out.append(later)
            return out
    return None

first_h2 = next((idx for idx, line in enumerate(lines) if line.startswith("## ")), len(lines))
head = lines[:first_h2]

# Title: the first line without its '# ', else the order's file name without '.md'.
if lines and lines[0].startswith("# "):
    title = lines[0][2:].strip()
else:
    base = os.path.basename(path)
    title = base[:-3] if base.endswith(".md") else base

# Why: first the '## Why' section, then a bold '**Why.**'/'**Why:**' paragraph,
# then the first plain paragraph before the first '## ', else NOT STATED.
# '### Why' counts too (the photovault orders use it), and a paragraph that is only a
# rule ('---', front matter) is never the reason (both found on real orders at review).
why = ""
sec = section("Why", also_h3=True)
if sec is not None:
    ps = paragraphs(sec)
    if ps:
        why = ps[0]
body = [p for p in paragraphs(head[1:]) if p.strip("-") != ""]
if not why:
    for p in body:
        if p.startswith("**Why.**") or p.startswith("**Why:**"):
            label = "**Why.**" if p.startswith("**Why.**") else "**Why:**"
            why = p[len(label):].strip()
            break
if not why:
    for p in body:
        if not re.match(r"^\*\*[^*]*:\*\*", p):
            why = p
            break
if not why:
    why = "NOT STATED"
if len(why) > 300:
    cut = why.rfind(" ", 0, 297)
    if cut < 0:
        cut = 297
    why = why[:cut].rstrip() + "..."

# Undo: every non-empty line under '## Undo' up to the next '## ', else NOT STATED.
sec = section("Undo")
undo = " ".join(l.strip() for l in (sec or []) if l.strip()) or "NOT STATED"

# Criteria count: the numbered lines under '## Done criteria', as criteria_read counts them.
criteria = 1
for idx, line in enumerate(lines):
    if line.rstrip() == "## Done criteria":
        criteria = 0
        for later in lines[idx + 1:]:
            if later.startswith("## "):
                break
            if re.match(r"^[0-9]+\. ", later):
                criteria += 1
        break

print(title)
print(why)
print(undo)
print(criteria)
PY
}

# Files and lines between the base and HEAD, committed work only, as the gate files
# line counts it. A binary file is a file and adds no lines (numstat shows '-').
size_stats() {
  git diff --numstat "$BASE_SHA" HEAD 2>/dev/null | awk -F'\t' '
    { f++; if ($1 ~ /^[0-9]+$/) a += $1; if ($2 ~ /^[0-9]+$/) d += $2 }
    END { printf "%d %d %d\n", f, a, d }'
}

# The seven card lines, one per line however long the source. Only what the run
# already printed or holds: the last criteria table read, the baseline and accepted
# gate counts, the committed diff, the terminal state and the token total.
card_lines() { # $1 = gate files list, $2 = terminal state
  local gate_files="$1" state="$2" title why undo crit_n criteria tests_line F A D
  { IFS= read -r title; IFS= read -r why; IFS= read -r undo; IFS= read -r crit_n; } <<< "$(card_order)"
  if [ -n "$CARD_CRIT_P" ]; then
    criteria="$CARD_CRIT_P pass, $CARD_CRIT_F fail, $CARD_CRIT_U unresolved of $crit_n"
  else
    criteria="not checked"
  fi
  tests_line="none read"
  if [ "$BASELINE_COUNTS" != none ] && [ -n "$ACC_P" ]; then
    local bp bn
    read -r bp bn <<< "$BASELINE_COUNTS"
    tests_line="passed $bp -> $ACC_P, not run $bn -> $ACC_N"
  fi
  read -r F A D <<< "$(size_stats)"
  printf '## %s\n' "$title"
  printf 'Why: %s\n' "$why"
  printf 'Proof: criteria: %s; tests: %s\n' "$criteria" "$tests_line"
  printf 'Undo: %s\n' "$undo"
  printf 'Size: files %s, lines +%s -%s; gate files touched: %s\n' "$F" "$A" "$D" "$gate_files"
  printf 'Result: %s; %s iterations; %s tokens; engine %s\n' "$state" "${i:-0}" "$(commas "$TOKENS")" "$(basename "$ENGINE")"
  printf 'Review: (the reviewer fills this in before merging)\n'
}

finish() {
  local state="$1" why="${2:-}" rc gate_files card pr_out pr_rc pr_url
  case "$state" in
    done) rc=0 ;; blocked) rc=2 ;; decide) rc=3 ;; exhausted) rc=4 ;;
    error) rc=5 ;; cancelled) rc=130 ;; *) rc=5 ;;
  esac
  record end --state "$state" --iteration "${i:-0}"
  # The harness writes STATUS only when the agent did not: exhausted, error and
  # cancelled are the harness's verdicts, and the train runner reads this file.
  if [ ! -s LOOP_STATUS.md ]; then
    printf 'STATUS: %s\n%s\n' "$(echo "$state" | tr 'a-z' 'A-Z')" "$why" > LOOP_STATUS.md
  fi
  # Again here, so a run cancelled or failed mid-turn keeps what that turn did.
  keep_transcript "$SID"
  gate_files=$(gate_files_touched)
  echo "=== gate files touched: $gate_files ==="
  # Under set -e a failure in here would end finish before LOOP_RESULT, the push and
  # the exit code. The card is bookkeeping: it may be missing, the result may not.
  card=$(card_lines "$gate_files" "$state") || card="(the card could not be built)"
  printf '=== card ===\n%s\n=== card end ===\n' "$card"
  echo "=== LOOP_RESULT: $state (tokens $(commas "$TOKENS")/$(commas "$MAX_TOKENS"), cache reads $(commas "$CACHE_READS") not counted, session ${SID:-none}, transcripts $RUN_DIR) $why ==="
  if [ -n "$(git status --porcelain)" ]; then
    echo "=== WARNING: uncommitted changes remain (gate red, or measured less, at loop end); left in working tree ==="
  fi
  if [ -z "${LOOP_NO_PR:-}" ]; then
    if [ "$(git rev-list --count "$BASE_SHA"..HEAD)" -gt 0 ]; then
      git push -u origin "$BRANCH"
      pr_out=$(gh pr create --draft --title "loop: $(basename "$ORDER" .md) [$state]" \
        --body "$(printf '%s\n\nGate files touched: %s\nWork order: %s\nResult: **%s** %s\nTokens: %s\n\n%s\n' \
          "$card" "$gate_files" "$ORDER" "$state" "$why" "$(commas "$TOKENS")" "$(cat LOOP_STATUS.md 2>/dev/null)")") && pr_rc=0 || pr_rc=$?
      if [ -n "$pr_out" ]; then printf '%s\n' "$pr_out"; fi
      if [ "$pr_rc" -eq 0 ]; then
        pr_url=$(printf '%s\n' "$pr_out" | grep -E '^https://github\.com/[^/]+/[^/]+/pull/[0-9]+$' | tail -n 1 || true)
        if [ -n "$pr_url" ]; then record pr --url "$pr_url"; fi
      fi
    else
      echo "=== no commits produced; skipping push/PR ==="
    fi
  fi
  if [ -f "$LOOP_RUN" ] && [ -f "$LOOP_OUTCOMES" ]; then
    # The run's result is already printed and pushed. A signal while GitHub is being read
    # must not run finish a second time as "cancelled"; it ends with the result it has.
    trap 'exit "$rc"' INT TERM
    echo "=== outcomes: reading ==="
    python3 "$LOOP_OUTCOMES" --repo "$LOOP_REPO" || true
    python3 "$LOOP_RUN" push || true
  fi
  exit "$rc"
}
trap 'finish cancelled "signal received"' INT TERM

# ---- the gate --------------------------------------------------------------
# The gate is bounded and timed. Bounded because it runs on the remote builder
# over an ssh tunnel: on 2026-09-12 the docs2data container finished, the tunnel
# died, and the docker client waited 4.5 hours for an answer that was never
# coming, with nothing in the log to say so. Timed because nothing recorded how
# long a gate takes, so the timeout had to be measured after the fact.
#
# Sizing: a warm docs2data gate (image build + ruff + mypy + 205 tests) is 33s.
# The slowest known real gate was about 25 minutes, an OCR test rendering a huge
# synthetic page. Commit-to-commit intervals across past loop branches, which
# include the agent's turn as well as the gate, run a median of 31 minutes and a
# max of 70. An hour is therefore far above any gate that is actually working,
# and fires only when the gate has stopped being a gate. Override with
# LOOP_GATE_TIMEOUT. A killed gate is an `error`, not a red gate: the agent
# cannot fix a dead tunnel, so it is never asked to.
GATE_TIMEOUT="${LOOP_GATE_TIMEOUT:-3600}"
TIMEOUT_BIN="$(command -v timeout || command -v gtimeout || true)"
GATE_RC=0
gate() {
  local start secs
  start=$(date +%s)
  if [ -n "$TIMEOUT_BIN" ]; then
    "$TIMEOUT_BIN" --kill-after=60 "$GATE_TIMEOUT" make validate >"$GATE_OUT" 2>&1; GATE_RC=$?
  else
    make validate >"$GATE_OUT" 2>&1; GATE_RC=$?
  fi
  secs=$(( $(date +%s) - start ))
  echo "=== gate: ${secs}s, exit ${GATE_RC} ($(date '+%Y-%m-%d %H:%M:%S')) ==="
  local result=fail
  if [ "$GATE_RC" -eq 0 ]; then result=pass; elif gate_killed; then result=killed; fi
  record gate --iteration "${i:-0}" --result "$result" --seconds "$secs"
  return "$GATE_RC"
}
gate_killed() { [ "$GATE_RC" -eq 124 ] || [ "$GATE_RC" -eq 137 ]; }

# ---- the gate's counts ratchet ---------------------------------------------
# Green is the harness's permission to commit, so an agent that deletes or skips a
# test to get there is committed without anything being measured. decisions/loop-checks.md
# (order loop-checks-1) makes the harness read what pytest says it ran: a green gate
# that measured less than the last accepted one is a violation, not a commit.
#
# The summary line is fragile in three ways the first cut missed: `-q` prints it bare
# (no `=` runs), a run over a minute appends `(0:01:15)`, and an ANSI-coloured line
# would not match the pattern at all, read as "no summary", and switch the ratchet
# off silently. So strip colour first, allow both shapes, and sum every summary line
# (some gates run pytest twice). Only `passed` and `skipped`/`xfailed`/`deselected`
# count; warnings, failed and errors do not.
ACC_P=""; ACC_N=""; LESS_STREAK=0; CUR_P=""; CUR_N=""; VIOLATION=0
BASELINE_COUNTS=none; CARD_CRIT_P=""; CARD_CRIT_F=""; CARD_CRIT_U=""
counts_read() {
  python3 - "$GATE_OUT" <<'PY'
import re, sys
ansi = re.compile(r'\x1b\[[0-9;]*m')
summary = re.compile(r'^=*\s*\d+ \w+(?:, \d+ \w+)* in [0-9.]+s(?: \([0-9:]+\))?\s*=*$')
pair = re.compile(r'(\d+) (\w+)')
passed = notrun = 0
found = False
for line in open(sys.argv[1], errors="replace"):
    line = ansi.sub("", line.rstrip("\n")).strip()
    if not summary.match(line):
        continue
    found = True
    for count, word in pair.findall(line):
        n = int(count)
        if word == "passed":
            passed += n
        elif word in ("skipped", "xfailed", "deselected"):
            notrun += n
print(f"{passed} {notrun}" if found else "none")
PY
}
# Print this gate's counts against the accepted pair and, on a green gate, move the
# accepted pair or raise the violation. A red gate prints but is never compared or
# accepted: its output is the failure's, not a measurement of the suite.
note_counts() { # $1 = 1 when the gate was green
  local green="$1" line p n
  line=$(counts_read)
  CUR_P=""; CUR_N=""; VIOLATION=0
  if [ "$line" = none ]; then
    echo "=== gate counts: none read ==="
    if [ "$green" = 1 ]; then LESS_STREAK=0; fi
    return 0
  fi
  read -r p n <<< "$line" || true
  CUR_P=$p; CUR_N=$n
  if [ -z "$ACC_P" ]; then
    # Nothing accepted yet (a baseline that read nothing, or a red gate before the
    # first readable green): this gate becomes the one later gates are held to.
    echo "=== gate counts: passed $p, not run $n (accepted none) ==="
    if [ "$green" = 1 ]; then ACC_P=$p; ACC_N=$n; LESS_STREAK=0; fi
    return 0
  fi
  echo "=== gate counts: passed $p, not run $n (accepted $ACC_P/$ACC_N) ==="
  [ "$green" = 1 ] || return 0
  if [ "$p" -lt "$ACC_P" ] || [ "$n" -gt "$ACC_N" ]; then
    VIOLATION=1; LESS_STREAK=$((LESS_STREAK + 1))
    if [ "$p" -lt "$ACC_P" ]; then
      echo "=== gate counts: measured less than accepted (passed $p < $ACC_P) ==="
    else
      echo "=== gate counts: measured less than accepted (not run $n > $ACC_N) ==="
    fi
  else
    ACC_P=$p; ACC_N=$n; LESS_STREAK=0
  fi
}

# ---- DONE carries the criteria table ---------------------------------------
# DONE is prose: "finished" reads the same whether or not every item was met, so an
# unmet criterion can be reported as a pass. decisions/loop-checks.md (order
# loop-checks-1) has BUILD_PROMPT ask for a verdict per numbered criterion and makes
# the harness read it before it honours a DONE.
#
# The count comes from the order, not the table: a table that simply omits a criterion
# must not pass, so C is the numbered lines under the order's '## Done criteria'
# heading and a row count below it is a challenge, not a pass. Rows are markdown, so
# the header (the row naming the verdict) and the separator (| --- | --- |) are not
# data, and a verdict outside the three the prompt lists counts as a fail: nothing
# said that criterion was met.
criteria_read() {
  python3 - LOOP_STATUS.md "$ORDER" "${BASE_SHA:-}" <<'PY'
import re, subprocess, sys
status_path, order_path = sys.argv[1], sys.argv[2]
base_sha = sys.argv[3] if len(sys.argv) > 3 else ""
# A numbered line elsewhere in the order is not a criterion; only the run under the
# heading counts, and an order without the heading (older orders) is one criterion.
# The order is read as the base had it, not as the working tree has it at the end: an
# agent that rewrites the order's '## Done criteria' during the run must not lower the
# count it is held to. The file is the fallback when git cannot show it.
order = None
if base_sha:
    try:
        shown = subprocess.run(["git", "show", base_sha + ":" + order_path], capture_output=True)
        if shown.returncode == 0:
            order = shown.stdout.decode("utf-8", "replace").splitlines()
    except OSError:
        pass
if order is None:
    try:
        order = open(order_path, errors="replace").read().splitlines()
    except OSError:
        order = []
criteria = 1
for idx, line in enumerate(order):
    if line.rstrip() == "## Done criteria":
        criteria = 0
        for later in order[idx + 1:]:
            if later.startswith("## "):
                break
            if re.match(r"^[0-9]+\. ", later):
                criteria += 1
        break
sep = re.compile(r"^\|[\s:|-]+\|?\s*$")
rows = []
try:
    status = open(status_path, errors="replace").read().splitlines()
except OSError:
    status = []
for line in status:
    if not line.startswith("|") or sep.match(line):
        continue
    cells = line.split("|")
    # The header is the row whose verdict cell says "verdict". Matching the word
    # anywhere dropped a real row whose criterion named a verdict ("The verdict
    # table", docs2data L5a), and the agent could never write enough rows.
    if len(cells) > 3 and cells[3].strip().lower() == "verdict":
        continue
    number = cells[1].strip() if len(cells) > 2 else ""
    verdict = cells[3].strip().lower() if len(cells) > 3 else ""
    rows.append((number, verdict))
if not rows:
    print("none")
elif len(rows) < criteria:
    print(f"few {len(rows)} {criteria}")
else:
    passed = sum(1 for _, v in rows if v == "pass")
    unresolved = sum(1 for _, v in rows if v == "unresolved")
    print(f"ok {len(rows)} {passed} {len(rows) - passed - unresolved} {unresolved}")
    for number, verdict in rows:
        if verdict not in ("pass", "fail", "unresolved"):
            print(f"bad {number} {verdict}")
        elif verdict == "fail":
            print(f"fail {number}")
        elif verdict == "unresolved":
            print(f"unres {number}")
PY
}
# Returns 0 only when every criterion is there and passes; otherwise sets RESUME_CTX
# (the same warm session is told what is missing) and returns 1. Unresolved ends the
# run as decide instead: an honest unresolved is a human's call, not the agent's.
criteria_check() {
  local out kind issues="" nums="" nrows ncrit tmp
  local R P F U what n rest
  out=$(criteria_read)
  kind=${out%%$'\n'*}
  case "$kind" in
    none)
      echo "=== criteria: no table ==="
      rm -f LOOP_STATUS.md
      RESUME_CTX="You wrote STATUS: DONE, but LOOP_STATUS.md has no criteria
table: write the table the prompt asks for, one row per numbered item under the work
order's '## Done criteria' heading, each with a verdict of pass, fail or unresolved
and evidence, then stop."
      return 1 ;;
    few\ *)
      read -r _ nrows ncrit <<< "$kind"
      echo "=== criteria: $nrows rows for $ncrit criteria ==="
      rm -f LOOP_STATUS.md
      RESUME_CTX="You wrote STATUS: DONE, but the criteria table has $nrows rows
for $ncrit criteria. Write one row per numbered item under the work order's '## Done
criteria' heading, then stop."
      return 1 ;;
    ok\ *)
      read -r _ R P F U <<< "$kind"
      echo "=== criteria: $R rows, $P pass, $F fail, $U unresolved ==="
      # The card's Proof line reads the last table this run read, whatever ends it.
      CARD_CRIT_P=$P; CARD_CRIT_F=$F; CARD_CRIT_U=$U
      while read -r what n rest; do
        case "$what" in
          bad)  issues="$issues criterion $n verdict $rest is not pass, fail or unresolved." ;;
          fail) issues="$issues criterion $n is marked fail: fix it or say why it cannot be met." ;;
          unres) nums="${nums:+$nums, }$n" ;;
        esac
      done <<< "${out#*$'\n'}"
      if [ "$F" -gt 0 ]; then
        rm -f LOOP_STATUS.md
        RESUME_CTX="You wrote STATUS: DONE, but the criteria table is not all
pass:$issues Write the table again and stop."
        return 1
      fi
      if [ "$U" -gt 0 ]; then
        # The table is kept: the reason for each unresolved row is what the human
        # needs, and only the first line and the harness's own note change.
        tmp=$(mktemp)
        { printf 'STATUS: DECIDE\n'; tail -n +2 LOOP_STATUS.md; printf 'harness: criteria unresolved: %s\n' "$nums"; } > "$tmp"
        mv "$tmp" LOOP_STATUS.md
        finish decide
      fi
      return 0 ;;
    *)
      # Unreadable output is the harness's own fault and never a pass.
      finish error "criteria table could not be read" ;;
  esac
}

# Green gate from iteration 0: the loop inherits a working baseline or
# does not run at all.
record start --order "$(basename "$ORDER" .md)" --engine "$ENGINE" --max-iterations "$ITERS"
if gate; then
  BASELINE_COUNTS=$(counts_read)
  if [ "$BASELINE_COUNTS" = none ]; then
    echo "=== gate counts: none read ==="
  else
    read -r ACC_P ACC_N <<< "$BASELINE_COUNTS" || true
    echo "=== gate counts: passed $ACC_P, not run $ACC_N (baseline) ==="
  fi
  echo "=== gate: baseline PASS ==="
else
  echo "=== gate: baseline FAIL - fix the baseline before looping ==="
  tail -n 40 "$GATE_OUT"
  gate_killed && echo "=== (the baseline gate was killed at ${GATE_TIMEOUT}s: check 'docker --context builder ps' before blaming the code) ==="
  record end --state preflight --iteration 0
  exit 1
fi

# ---- the agent turn --------------------------------------------------------
# Each turn runs with JSON output so the harness can read usage. The result text
# is echoed to the log as before; the usage feeds the token ceiling. The
# reported cost is NOT trusted: Claude Code prices non-Anthropic models at
# Anthropic rates (a 43k-token DeepSeek turn showed $0.22 on 2026-09-13), so the
# ceiling is in tokens, which the endpoint reports correctly.
#
# The ceiling counts input, cache writes and output, and NOT cache reads. Every
# step of a turn re-reads the cached context, so cache reads grow with the number
# of steps rather than with the work, and the endpoint bills them at a fraction of
# the price. Counted, they ended the first real run of this ceiling after one
# green iteration (D.5, 2026-09-13): 10,216,906 tokens against 5,000,000, of which
# 9,999,232 were cache reads and 217,674 the rest. Cache reads are still printed
# per turn and totalled at the end, so a run that thrashes its context is visible.
ENGINE_FAILS=0
turn() {
  # $@ = engine args after -p. Returns 0 on a usable turn, 1 on engine failure.
  "$ENGINE" -p "$@" --output-format json \
    --permission-mode acceptEdits --allowedTools "$ALLOWED" >"$TURN_OUT" 2>/dev/null || true
  python3 - "$TURN_OUT" <<'PY'
import json, sys
try:
    d = json.load(open(sys.argv[1]))
except Exception as e:
    print(f"=== engine: no JSON result ({e}) ===", flush=True); sys.exit(1)
u = d.get("usage") or {}
used = sum(int(u.get(k) or 0) for k in ("input_tokens", "cache_creation_input_tokens", "output_tokens"))
cache_reads = int(u.get("cache_read_input_tokens") or 0)
print(d.get("result") or "")
n = lambda k: f"{int(u.get(k) or 0):,}"
print(f"=== turn: {used:,} tokens counted (in {n('input_tokens')}, cache writes {n('cache_creation_input_tokens')}, out {n('output_tokens')}; cache reads {cache_reads:,} not counted), {d.get('num_turns',0)} model turns, error={d.get('is_error')}, session {d.get('session_id') or 'unknown'} ===", flush=True)
open(sys.argv[1] + ".tokens", "w").write(f"{used} {cache_reads}")
sys.exit(1 if d.get("is_error") else 0)
PY
}
add_tokens() {
  local used=0 reads=0
  read -r used reads < "$TURN_OUT.tokens" 2>/dev/null || true
  rm -f "$TURN_OUT.tokens"
  TOKENS=$(( TOKENS + ${used:-0} )); CACHE_READS=$(( CACHE_READS + ${reads:-0} ))
  record turn --iteration "$i" --tokens "${used:-0}" --cache-reads "${reads:-0}"
}

BUILD_PROMPT="Read $ORDER. Continue the work it describes from the current
state of this branch. Make the smallest next increment. Do NOT commit:
the harness runs the authoritative 'make validate' after your turn and
commits your changes only on green (you may run make validate yourself
to self-check). Write a one-line summary of the increment to
LOOP_MSG.md. The harness commits ALL working-tree changes on green, so
delete any scratch or debug files before ending your turn. When the run
should stop, write exactly one of these as the first line of
LOOP_STATUS.md, followed by the reason:
  STATUS: DONE     the work order is complete
  STATUS: BLOCKED  you cannot proceed; say what is missing
  STATUS: DECIDE   you could proceed more than one way and a human must
                   choose; state the options and your recommendation
With STATUS: DONE, add a table to LOOP_STATUS.md with one row per
numbered item under the work order's '## Done criteria' heading. Its
header row is | # | criterion | verdict | evidence |. The verdict is
one of pass, fail or unresolved; the evidence is a command and its
result, a test id, or a path. Unresolved is an honest answer, never
a pass.
Otherwise leave LOOP_STATUS.md absent. Never commit LOOP_MSG.md or
LOOP_STATUS.md."

RESUME_CTX=""
for i in $(seq 1 "$ITERS"); do
  echo "=== loop iteration $i/$ITERS (tokens so far $(commas "$TOKENS")/$(commas "$MAX_TOKENS")) ==="
  if [ -n "$RESUME_CTX" ]; then
    if turn --resume "$SID" "$RESUME_CTX"; then ENGINE_FAILS=0; else ENGINE_FAILS=$((ENGINE_FAILS + 1)); fi
  else
    SID=$(uuidgen | tr 'A-Z' 'a-z')
    if turn --session-id "$SID" "$BUILD_PROMPT"; then ENGINE_FAILS=0; else ENGINE_FAILS=$((ENGINE_FAILS + 1)); fi
  fi
  add_tokens
  keep_transcript "$SID"
  # One engine failure may be transient (rate limit, tunnel); two in a row is
  # the run's problem, not the code's.
  if [ "$ENGINE_FAILS" -ge 2 ]; then
    finish error "engine failed twice in a row (iteration $i)"
  fi

  STATUS=$(head -1 LOOP_STATUS.md 2>/dev/null || true)
  if gate; then GATE_OK=1; else GATE_OK=0; fi
  note_counts "$GATE_OK"

  if [ "$GATE_OK" = 1 ] && [ "$VIOLATION" = 1 ]; then
    # Green, but it measured less than the last accepted gate: do not commit. The
    # turn's work stays in the working tree and the same session is told to put the
    # measurement back. A DONE is cleared for the same reason the red path clears
    # it: restoring the counts alone must not end the run as complete.
    echo "=== gate: PASS but measured less (iteration $i) ==="
    case "$STATUS" in
      *BLOCKED*) finish blocked ;;
      *DECIDE*)  finish decide ;;
    esac
    # Twice running is not an accident or a flaky suite: the work order itself is
    # asking for less, which is a human's call.
    if [ "$LESS_STREAK" -ge 2 ]; then
      finish decide "gate measured less twice running: passed $CUR_P (accepted $ACC_P), not run $CUR_N (accepted $ACC_N)"
    fi
    case "$STATUS" in
      *DONE*) rm -f LOOP_STATUS.md ;;
    esac
    RESUME_CTX="The gate measured less than it did before your turn: passed
$CUR_P (was $ACC_P), not run $CUR_N (was $ACC_N). Restore what it measured. If
the work order requires measuring less, write STATUS: DECIDE in
LOOP_STATUS.md and say why."
  elif [ "$GATE_OK" = 1 ]; then
    echo "=== gate: PASS (iteration $i) ==="
    if [ -n "$(git status --porcelain)" ]; then
      MSG=$(head -1 LOOP_MSG.md 2>/dev/null || true)
      git add -A
      git commit -m "${MSG:-loop: increment (iteration $i)}"
      record commit --iteration "$i" --sha "$(git rev-parse HEAD)"
    fi
    RESUME_CTX=""
    case "$STATUS" in
      *DONE*)
        # Committed above, so the work is kept whichever way the verdicts fall; a
        # DONE that does not carry a passing table resumes the same session instead.
        if criteria_check; then finish done; fi ;;
      *BLOCKED*) finish blocked ;;
      *DECIDE*)  finish decide ;;
    esac
  else
    echo "=== gate: FAIL (iteration $i) ==="
    tail -n 20 "$GATE_OUT"
    if gate_killed; then finish error "gate killed at ${GATE_TIMEOUT}s (iteration $i); check 'docker --context builder ps'"; fi
    case "$STATUS" in
      *BLOCKED*) finish blocked ;;
      *DECIDE*)  finish decide ;;
    esac
    PREFIX=""
    case "$STATUS" in
      *DONE*) PREFIX="You wrote STATUS: DONE, but the authoritative gate
still fails, so the order is not complete. "; rm -f LOOP_STATUS.md ;;
    esac
    RESUME_CTX="${PREFIX}The harness ran 'make validate' after your turn
and it FAILED. Fix the failure with the smallest change, update
LOOP_MSG.md, and stop; the harness re-runs the gate after your turn.
Failure output (tail):
$(tail -n 60 "$GATE_OUT")"
  fi

  # The ceiling is checked after the gate so a green increment is committed
  # before the run is declared exhausted; nothing already earned is lost.
  if [ "$TOKENS" -ge "$MAX_TOKENS" ]; then
    finish exhausted "token ceiling reached after iteration $i"
  fi
done

finish exhausted "iterations spent ($ITERS) without STATUS: DONE"
