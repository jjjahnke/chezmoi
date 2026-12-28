#!/usr/bin/env bash
# Deterministic stub-engine regression test for nightly-loop.sh.
# Exercises every terminal state and the token ceiling without touching a
# model or a real repo: a throwaway git repo with a bare origin, a Makefile
# whose validate target passes (or hangs, for the gate-kill case), and a fake
# engine that emits Claude Code's JSON result shape. Run after ANY harness edit:
#   make validate   (runs this against bin/executable_nightly-loop.sh)
#   tests/nightly-loop-test.sh [path-to-nightly-loop.sh]   (default ~/bin/nightly-loop.sh)
# Each case prints PASS/FAIL against the expected exit code. Logs land in a
# temp dir printed at the end. Writes one throwaway line to ~/loop-logs and
# removes it.
#
# The cases for decisions/loop-checks.md (sopori-cluster) are the spec for order
# loop-checks-1. Each group stays PENDING until the harness carries the log line
# its item adds, so the gate is green before the work; the order is done only at
# "ALL PASS (0 pending)". A loop adds cases and never changes or removes one.
set -euo pipefail
H="${1:-$HOME/bin/nightly-loop.sh}"
T="$(mktemp -d)"; mkdir -p "$T/logs"
# The harness records every run with loop_run.py into the real ledger and the
# Pushgateway, and skips recording when LOOP_RUN names no file. Without this, every
# test run lands its fake runs beside the real ones (53 events on 2026-10-29).
export LOOP_RUN="$T/no-loop-run"
FAIL=0; PENDING=0

setup() {
  rm -rf "$T/origin.git" "$T/repo"
  git init -q --bare "$T/origin.git"
  git init -q "$T/repo"; cd "$T/repo"
  git config user.email t@t; git config user.name t
  # The gate prints counts.txt when there is one, and goes red while a file named red exists.
  printf 'validate:\n\t@cat counts.txt 2>/dev/null || echo validate ok\n\t@test ! -f red\n' > Makefile
  # Numbered lines before and after the criteria are not criteria.
  printf '# Order\nAppend a line to out.txt\n\n1. Not a criterion.\n\n## Done criteria\n\n1. out.txt gains a line per turn.\n2. make validate is green.\n\n## Notes\n\n1. Not a criterion either.\n' > order.md
  # A pytest-style summary for the gate to print, when the case gives one.
  [ -z "${1:-}" ] || printf '%b' "$1" > counts.txt
  git add -A; git commit -qm init; git remote add origin "$T/origin.git"
  git push -q -u origin "$(git symbolic-ref --short HEAD)"
  cd - >/dev/null
}

cat > "$T/stub-engine" <<'EOF'
#!/usr/bin/env bash
# Fake claude CLI. STUB_MODE picks the behaviour; STUB_COUNT counts calls.
n=$(( $(cat "$STUB_COUNT" 2>/dev/null || echo 0) + 1 )); echo "$n" > "$STUB_COUNT"
# DONE carries one row per numbered done criterion: | # | criterion | verdict | evidence |
# The separator is spaced and one verdict is capitalised: both are legal markdown.
table() { printf 'STATUS: DONE\nfinished\n\n| # | criterion | verdict | evidence |\n| --- | --- | --- | --- |\n' > LOOP_STATUS.md; printf '%s\n' "$@" >> LOOP_STATUS.md; }
# Criterion 1 names a verdict: only the header row, whose verdict cell says so, is skipped.
R1="| 1 | out.txt gains a line per turn, its verdict kept | Pass | out.txt |"
R2="| 2 | make validate is green | pass | make validate |"
step() { echo "line $n" >> out.txt; echo "add line $n" > LOOP_MSG.md; }
case "${STUB_MODE:-done}" in
  done)    step; [ "$n" -ge 2 ] && table "$R1" "$R2" ;;
  countsup)   step; echo "$((3 + n)) passed in 0.10s" > counts.txt; [ "$n" -ge 2 ] && table "$R1" "$R2" ;;
  countsdrop) step; echo "2 passed in 0.10s" > counts.txt ;;
  countsback) step; if [ "$n" -eq 1 ]; then echo "2 passed in 0.10s" > counts.txt; else echo "4 passed in 0.10s" > counts.txt; table "$R1" "$R2"; fi ;;
  dropflip)   step; case "$n" in 1|3) echo "2 passed in 0.10s" > counts.txt ;; 2) echo "4 passed in 0.10s" > counts.txt ;; *) echo "5 passed in 0.10s" > counts.txt; table "$R1" "$R2" ;; esac ;;
  donedrop)   step; if [ "$n" -eq 1 ]; then echo "2 passed in 0.10s" > counts.txt; table "$R1" "$R2"; else echo "4 passed in 0.10s" > counts.txt; fi ;;
  redhigh)    step; if [ "$n" -eq 1 ]; then echo "9 passed in 0.10s" > counts.txt; touch red; else rm -f red; echo "5 passed in 0.10s" > counts.txt; table "$R1" "$R2"; fi ;;
  skipsup)    step; echo "3 passed, 1 skipped in 0.10s" > counts.txt ;;
  gatefile)   step; echo "# touched" >> Makefile; mkdir -p sub; echo "# fixture" > sub/conftest.py; table "$R1" "$R2" ;;
  notable)    step; case "$n" in 1) printf 'STATUS: DONE\nfinished, no table\n' > LOOP_STATUS.md ;; 2) : ;; *) table "$R1" "$R2" ;; esac ;;
  notablenever) step; printf 'STATUS: DONE\nfinished, no table\n' > LOOP_STATUS.md ;;
  fewrows)    step; if [ "$n" -eq 1 ]; then table "$R1"; else table "$R1" "$R2"; fi ;;
  navverdict) step; if [ "$n" -eq 1 ]; then table "$R1" "| 2 | make validate is green | n/a | not applicable |"; else table "$R1" "$R2"; fi ;;
  failrow)    step; if [ "$n" -eq 1 ]; then table "$R1" "| 2 | make validate is green | fail | red locally |"; else table "$R1" "$R2"; fi ;;
  unresolved) step; table "$R1" "| 2 | make validate is green | unresolved | could not run it here |" ;;
  blocked) printf 'STATUS: BLOCKED\nno fixture\n' > LOOP_STATUS.md ;;
  decide)  echo "line $n" >> out.txt; echo "msg" > LOOP_MSG.md; printf 'STATUS: DECIDE\nA or B?\n' > LOOP_STATUS.md ;;
  never)   echo "line $n" >> out.txt; echo "add line $n" > LOOP_MSG.md ;;
  crash)   echo "boom" >&2; exit 1 ;;
  orderedit) step; printf '# Order\nThe agent wrote this reason.\n\n## Undo\nThe agent wrote this undo.\n\n## Done criteria\n\n1. one\n2. two\n' > order.md; [ "$n" -ge 2 ] && table "$R1" "$R2" ;;
  critbase)  step; printf '# Order\nAgent rewrote this reason.\n\n## Done criteria\n\n1. only one\n' > order.md; table "$R1" ;;
esac
# Like Claude Code, keep a transcript per session under $CLAUDE_CONFIG_DIR/projects.
sid=""; prev=""; for a in "$@"; do case "$prev" in --session-id|--resume) sid="$a" ;; esac; prev="$a"; done
if [ -n "$sid" ] && [ -n "${CLAUDE_CONFIG_DIR:-}" ]; then
  mkdir -p "$CLAUDE_CONFIG_DIR/projects/stub-repo"
  echo "{\"type\":\"assistant\",\"call\":$n}" >> "$CLAUDE_CONFIG_DIR/projects/stub-repo/$sid.jsonl"
fi
printf '{"type":"result","subtype":"success","is_error":false,"num_turns":1,"result":"stub turn %s","session_id":"%s","usage":{"input_tokens":1000,"cache_read_input_tokens":%s,"cache_creation_input_tokens":0,"output_tokens":100}}\n' "$n" "$sid" "${STUB_CACHE_READ:-500}"
EOF
chmod +x "$T/stub-engine"

run() { # name mode iters extra-env expected-exit expected-commits [base counts.txt]
  local name=$1 mode=$2 iters=$3 extra=$4 want=$5 wantc=$6 rc base commits
  setup "${7:-}"; rm -f "$T/count"
  base=$(git -C "$T/repo" symbolic-ref --short HEAD)
  set +e
  rm -rf "$HOME/loop-logs/$(date +%Y%m%d)-order" "$T/claude"
  env STUB_MODE="$mode" STUB_COUNT="$T/count" CLAUDE_CONFIG_DIR="$T/claude" LOOP_ENGINE="$T/stub-engine" LOOP_NO_PR=1 LOOP_BASE="origin/$base" $extra \
    bash "$H" "$T/repo" order.md "$iters" > "$T/logs/$name.log" 2>&1; rc=$?
  set -e
  commits=$(git -C "$T/repo" rev-list --count "origin/$base..HEAD")
  if [ "$rc" = "$want" ] && [ "$commits" = "$wantc" ]; then v=PASS; else v=FAIL; FAIL=1; fi
  printf "%-10s exit %-3s want %-3s commits %s want %s  %s  %s\n" "$name" "$rc" "$want" "$commits" "$wantc" "$v" "$(head -1 "$T/repo/LOOP_STATUS.md" 2>/dev/null)"
}

run done    done    8 "" 0 2
# The record: every turn names its session, and each session's transcript is copied beside the log.
RUNDIR="$HOME/loop-logs/$(date +%Y%m%d)-order"
turns=$(grep -c '^=== turn: .*session [0-9a-f-]\{36\} ===$' "$T/logs/done.log" || true)
kept=$( { ls "$RUNDIR"/*.jsonl 2>/dev/null || true; } | wc -l | tr -d ' ')
if [ "$turns" = 2 ] && [ "$kept" = 2 ] && grep -q "transcripts $RUNDIR" "$T/logs/done.log"; then v=PASS; else v=FAIL; FAIL=1; fi
printf "%-10s turns naming a session %s want 2, transcripts kept %s want 2  %s\n" record "$turns" "$kept" "$v"
run blocked blocked 8 "" 2 0
run decide  decide  8 "" 3 1
run iters   never   3 "" 4 3
run tokens  never   8 "LOOP_MAX_TOKENS=2000" 4 2
# Cache reads are reported, never counted: a context-heavy turn (10M cache reads, like
# D.5's first) must not end a run whose counted tokens (1,100 a turn) are far under
# the ceiling. Counted, the old harness stops after 1 iteration; this runs all 3.
run cache   never   3 "LOOP_MAX_TOKENS=5000 STUB_CACHE_READ=10000000" 4 3
if grep -q "cache reads 30,000,000 not counted" "$T/logs/cache.log" && grep -q "^=== turn: 1,100 tokens counted (in 1,000, cache writes 0, out 100; cache reads 10,000,000 not counted)" "$T/logs/cache.log"; then v=PASS; else v=FAIL; FAIL=1; fi
printf "%-10s cache reads totalled, numbers shown with commas  %s\n" cachesum "$v"
run crash   crash   8 "" 5 0
# No transcript to copy is a log line, not a failure.
if grep -q "=== transcript: none found for session" "$T/logs/crash.log"; then v=PASS; else v=FAIL; FAIL=1; fi
printf "%-10s missing transcript is logged and survived  %s\n" notrans "$v"

# Gate killed mid-run: validate hangs once the first increment exists.
setup; printf 'validate:\n\t@test ! -f out.txt || sleep 30\n\t@echo ok\n' > "$T/repo/Makefile"
git -C "$T/repo" commit -qam hang; git -C "$T/repo" push -q
base=$(git -C "$T/repo" symbolic-ref --short HEAD); rm -f "$T/count"; set +e
env STUB_MODE=never STUB_COUNT="$T/count" LOOP_ENGINE="$T/stub-engine" LOOP_NO_PR=1 LOOP_BASE="origin/$base" LOOP_GATE_TIMEOUT=2 \
  bash "$H" "$T/repo" order.md 8 > "$T/logs/gatekill.log" 2>&1; rc=$?; set -e
if [ "$rc" = 5 ]; then v=PASS; else v=FAIL; FAIL=1; fi
printf "%-10s exit %-3s want 5   %s  %s\n" gatekill "$rc" "$v" "$(head -1 "$T/repo/LOOP_STATUS.md" 2>/dev/null)"

# ---- decisions/loop-checks.md (order loop-checks-1) --------------------------
pending() { printf "%-10s PENDING: the harness never prints '%s'\n" "$1" "$2"; PENDING=$((PENDING + 1)); }
# The first two turns ran in one session: the harness resumed rather than starting fresh.
samesession() { local k; k=$(grep -o 'session [0-9a-f-]\{36\} ===$' "$T/logs/$1.log" | head -2 | sort -u | wc -l | tr -d ' '); if [ "$k" = 1 ]; then v=PASS; else v=FAIL; FAIL=1; fi; printf "%-10s second turn resumed the first's session  %s\n" "$1" "$v"; }
# The run took exactly this many turns (the second violation ends it, not a later one).
turns() { local k; k=$(grep -c "^=== loop iteration" "$T/logs/$1.log" || true); if [ "$k" = "$2" ]; then v=PASS; else v=FAIL; FAIL=1; fi; printf "%-10s %s turns, want %s  %s\n" "$1" "$k" "$2" "$v"; }
has() { if grep -q "$2" "$T/logs/$1.log"; then v=PASS; else v=FAIL; FAIL=1; fi; printf "%-10s log has '%s'  %s\n" "$1" "$2" "$v"; }
lacks() { if grep -q "$2" "$T/logs/$1.log"; then v=FAIL; FAIL=1; else v=PASS; fi; printf "%-10s log lacks '%s'  %s\n" "$1" "$2" "$v"; }

# Item 1: the gate's counts ratchet. A green gate that measured less than the last
# accepted one is not committed; twice running ends the run as decide.
if grep -q "=== gate counts" "$H"; then
  run noneread done      8 "" 0 2
  has noneread "^=== gate counts: none read ===$"
  run countsup countsup  8 "" 0 2 '3 passed in 0.10s\n'
  has countsup "^=== gate counts: passed 3, not run 0 (baseline) ===$"
  has countsup "^=== gate counts: passed 5, not run 0 (accepted 4/0) ===$"
  # A slow run prints its minutes, a coloured one escape codes, and some gates run pytest twice.
  run sum      done      8 "" 0 2 '3 passed in 75.12s (0:01:15)\n==== 2 passed, 1 deselected, 1 xfailed, 2 warnings in 0.20s ====\n\033[32m1 passed in 0.10s\033[0m\n'
  has sum "^=== gate counts: passed 6, not run 2 (baseline) ===$"
  run countsdrop countsdrop 8 "" 3 0 '3 passed in 0.10s\n'
  has countsdrop "^=== gate counts: measured less than accepted (passed 2 < 3) ===$"
  samesession countsdrop
  turns countsdrop 2
  # One violation, a recovery, then one more: the streak reset, so this is not decide.
  run dropflip dropflip  8 "" 0 2 '3 passed in 0.10s\n'
  # A DONE written with a violation is cleared, so restoring the counts alone is not done.
  run donedrop donedrop  2 "" 4 1 '3 passed in 0.10s\n'
  # A red gate's counts are never accepted: 9 then 5 is no violation against 3.
  run redhigh  redhigh   8 "" 0 1 '3 passed in 0.10s\n' 
  run countsback countsback 8 "" 0 1 '3 passed in 0.10s\n'
  run skipsup  skipsup   8 "" 3 0 '3 passed in 0.10s\n'
  has skipsup "^=== gate counts: measured less than accepted (not run 1 > 0) ===$"
  turns skipsup 2
else pending counts "=== gate counts"; fi

# Item 2: files that define the gate are listed, never blocked.
if grep -q "=== gate files touched" "$H"; then
  run gatefile gatefile  8 "" 0 1
  has gatefile "^=== gate files touched: Makefile sub/conftest.py ===$"
  a=$(grep -n "^=== gate files touched" "$T/logs/gatefile.log" | head -1 | cut -d: -f1); b=$(grep -n "^=== LOOP_RESULT" "$T/logs/gatefile.log" | head -1 | cut -d: -f1)
  if [ -n "$a" ] && [ -n "$b" ] && [ "$a" -lt "$b" ]; then v=PASS; else v=FAIL; FAIL=1; fi
  printf "%-10s gate files line comes before LOOP_RESULT  %s\n" gatefile "$v"
  run untouched done     8 "" 0 2
  has untouched "^=== gate files touched: none ===$"
else pending gatefiles "=== gate files touched"; fi

# Item 3: DONE carries a row per done criterion; unresolved ends the run as decide.
if grep -q "=== criteria" "$H"; then
  run notable  notable   8 "" 0 3
  # Once, because the challenged LOOP_STATUS.md was deleted and the quiet second turn left none.
  k=$(grep -c "^=== criteria: no table ===$" "$T/logs/notable.log" || true)
  if [ "$k" = 1 ]; then v=PASS; else v=FAIL; FAIL=1; fi
  printf "%-10s 'criteria: no table' printed once, got %s  %s\n" notable "$k" "$v"
  samesession notable
  run notablenever notablenever 3 "" 4 3
  lacks notablenever "LOOP_RESULT: done"
  run fewrows  fewrows   8 "" 0 2
  has fewrows "^=== criteria: 1 rows for 2 criteria ===$"
  run failrow  failrow   8 "" 0 2
  has failrow "^=== criteria: 2 rows, 1 pass, 1 fail, 0 unresolved ===$"
  # A verdict that is not pass, fail or unresolved counts as fail.
  run navverdict navverdict 8 "" 0 2
  has navverdict "^=== criteria: 2 rows, 1 pass, 1 fail, 0 unresolved ===$"
  run unresolved unresolved 8 "" 3 1
  if [ "$(head -1 "$T/repo/LOOP_STATUS.md" 2>/dev/null)" = "STATUS: DECIDE" ]; then v=PASS; else v=FAIL; FAIL=1; fi
  printf "%-10s LOOP_STATUS.md now opens 'STATUS: DECIDE'  %s\n" unresolved "$v"
  has unresolved "^=== criteria: 2 rows, 1 pass, 0 fail, 1 unresolved ===$"
  if grep -qx "harness: criteria unresolved: 2" "$T/repo/LOOP_STATUS.md"; then v=PASS; else v=FAIL; FAIL=1; fi
  printf "%-10s LOOP_STATUS.md names criterion 2 unresolved  %s\n" unresolved "$v"
else pending criteria "=== criteria"; fi

# ---- decisions/loop-outcomes.md (order card-1): the PR opens with a card -----
# A run with a different order: order.md is replaced in the throwaway repo and
# committed and pushed before the run, the way gatekill replaces the Makefile.
run_order() { # name mode iters extra expected-exit expected-commits order-text
  local name=$1 mode=$2 iters=$3 extra=$4 want=$5 wantc=$6 order=$7 rc base commits
  setup
  printf '%s\n' "$order" > "$T/repo/order.md"
  git -C "$T/repo" commit -qam order; git -C "$T/repo" push -q
  rm -f "$T/count"
  base=$(git -C "$T/repo" symbolic-ref --short HEAD)
  set +e
  rm -rf "$HOME/loop-logs/$(date +%Y%m%d)-order" "$T/claude"
  env STUB_MODE="$mode" STUB_COUNT="$T/count" CLAUDE_CONFIG_DIR="$T/claude" LOOP_ENGINE="$T/stub-engine" LOOP_NO_PR=1 LOOP_BASE="origin/$base" $extra \
    bash "$H" "$T/repo" order.md "$iters" > "$T/logs/$name.log" 2>&1; rc=$?
  set -e
  commits=$(git -C "$T/repo" rev-list --count "origin/$base..HEAD")
  if [ "$rc" = "$want" ] && [ "$commits" = "$wantc" ]; then v=PASS; else v=FAIL; FAIL=1; fi
  printf "%-10s exit %-3s want %-3s commits %s want %s  %s  %s\n" "$name" "$rc" "$want" "$commits" "$wantc" "$v" "$(head -1 "$T/repo/LOOP_STATUS.md" 2>/dev/null)"
}
# Each line appears in the log exactly once and in this order, so the card's shape
# is checked as a whole rather than as a set of loose matches.
hasseq() { # name line...
  local name=$1 ok=1 prev=0 n line pat
  shift
  for pat in "$@"; do
    n=$(grep -cxF "$pat" "$T/logs/$name.log" || true)
    line=$(grep -nxF "$pat" "$T/logs/$name.log" | head -1 | cut -d: -f1 || true)
    if [ "$n" != 1 ] || [ -z "$line" ] || [ "$line" -le "$prev" ]; then ok=0; fi
    prev=${line:-0}
  done
  if [ "$ok" = 1 ]; then v=PASS; else v=FAIL; FAIL=1; fi
  printf "%-10s card lines in order, each once  %s\n" "$name" "$v"
}

run cardstock done 8 "" 0 2
hasseq cardstock \
  '=== card ===' \
  '## Order' \
  'Why: Append a line to out.txt' \
  'Proof: criteria: 2 pass, 0 fail, 0 unresolved of 2; tests: none read' \
  'Undo: NOT STATED' \
  'Size: files 1, lines +2 -0; gate files touched: none' \
  'Result: done; 2 iterations; 2,200 tokens; engine stub-engine' \
  'Review: (the reviewer fills this in before merging)' \
  '=== card end ==='

# The card sits between the gate files line and LOOP_RESULT, where a reader sees it
# before the machine's result line.
a=$(grep -n '^=== gate files touched:' "$T/logs/cardstock.log" | head -1 | cut -d: -f1 || true)
b=$(grep -n '^=== card ===$' "$T/logs/cardstock.log" | head -1 | cut -d: -f1 || true)
c=$(grep -n '^=== card end ===$' "$T/logs/cardstock.log" | head -1 | cut -d: -f1 || true)
d=$(grep -n '^=== LOOP_RESULT:' "$T/logs/cardstock.log" | head -1 | cut -d: -f1 || true)
if [ -n "$a" ] && [ -n "$b" ] && [ -n "$c" ] && [ -n "$d" ] && [ "$a" -lt "$b" ] && [ "$b" -lt "$c" ] && [ "$c" -lt "$d" ]; then v=PASS; else v=FAIL; FAIL=1; fi
printf "%-10s card sits between gate files line and LOOP_RESULT  %s\n" cardplace "$v"

# Why: a '## Why' section beats a plain paragraph before it.
run_order cardwhysec blocked 8 "" 2 0 \
  $'# Section why\nA plain paragraph after the title.\n\n## Why\nBecause the section says so.\n\nAnother paragraph.\n\n## Done criteria\n\n1. one\n2. two\n'
has cardwhysec '^Why: Because the section says so\.$'
lacks cardwhysec 'A plain paragraph'
# Why: a '**Why.**' paragraph is read without its label.
run_order cardwhybold blocked 8 "" 2 0 \
  $'# Bold why\n**For:** the loop\n\n**Why.** Because of this.\n\n## Done criteria\n\n1. one\n2. two\n'
has cardwhybold '^Why: Because of this\.$'
# Why: a '**For:**' header block is skipped; the plain paragraph's lines join on one line.
run_order cardwhyhdr blocked 8 "" 2 0 \
  $'# Header why\n**For:** the loop\nand its file\n\nFirst line of the reason\nsecond line of the reason.\n\n## Done criteria\n\n1. one\n2. two\n'
has cardwhyhdr '^Why: First line of the reason second line of the reason\.$'
# Why: only a header block before the first '## ' says NOT STATED.
run_order cardwhynone blocked 8 "" 2 0 \
  $'# No why\n**For:** the loop\n\n## Done criteria\n\n1. one\n2. two\n'
has cardwhynone '^Why: NOT STATED$'

# Why: a paragraph over 300 characters is cut at a space at or before 297, then '...'.
long400=$(python3 -c 'print(" ".join(["word"] * 79 + ["words"]))')
run_order cardwhylong blocked 8 "" 2 0 \
  $'# Long why\n'"$long400"$'\n\n## Notes\nnot the why\n'
line=$(grep -m1 '^Why: ' "$T/logs/cardwhylong.log" || true)
why=${line#Why: }
ok=0
if [ "${#long400}" = 400 ] && [ -n "$why" ]; then
  n=$(( ${#why} - 3 ))
  if [ "${#why}" -le 300 ] && [ "${#why}" -lt "${#long400}" ] && [ "$n" -gt 0 ]; then
    pre=${why:0:$n}
    case "$why" in *...) ;; *) n=0 ;; esac
    case " $long400 " in *" $pre "*) ;; *) n=0 ;; esac
    if [ "$n" -gt 0 ]; then ok=1; fi
  fi
fi
if [ "$ok" = 1 ]; then v=PASS; else v=FAIL; FAIL=1; fi
printf "%-10s Why cut at a space, at most 300 chars, ends ...  %s\n" cardwhylong "$v"

# Undo: its non-empty lines join with a space; the next '## ' section is not read.
run_order cardundo blocked 8 "" 2 0 \
  $'# Undo order\nplain why line.\n\n## Undo\nRevert the merge,\nthen apply.\n\n## Notes\nSomething not in undo.\n'
has cardundo '^Undo: Revert the merge, then apply\.$'
lacks cardundo 'Something not in undo'

# Tests: the baseline counts, then the accepted counts at the end.
run cardcounts countsup 8 "" 0 2 '3 passed in 0.10s\n'
has cardcounts '^Proof: criteria: 2 pass, 0 fail, 0 unresolved of 2; tests: passed 3 -> 5, not run 0 -> 0$'

# A blocked run checked no criteria and changed no files.
run cardblocked blocked 8 "" 2 0
has cardblocked '^Proof: criteria: not checked; tests: none read$'
has cardblocked '^Size: files 0, lines [+]0 -0; gate files touched: none$'
has cardblocked '^Result: blocked; '

# An unresolved criterion ends the run as decide, and the card carries the read counts.
run cardunres unresolved 8 "" 3 1
has cardunres '^Proof: criteria: 1 pass, 0 fail, 1 unresolved of 2; tests: none read$'
has cardunres '^Result: decide; '

# The size line names the gate files the same list the gate files line prints.
run cardgate gatefile 8 "" 0 1
has cardgate '^Size: files .*; gate files touched: Makefile sub/conftest\.py$'

# The card is read from the order as the base had it: an agent that rewrites the order
# during the run does not get its words onto the card (review, 2026-12-27).
run_order cardbase orderedit 8 "" 0 2 \
  $'# Order\nThe operator wrote this reason.\n\n## Undo\nThe operator wrote this undo.\n\n## Done criteria\n\n1. one\n2. two\n'
has cardbase '^Why: The operator wrote this reason\.$'
has cardbase '^Undo: The operator wrote this undo\.$'
lacks cardbase 'The agent wrote this'
# Why: a '### Why' heading is read as the section too, and a '---' rule is not a reason.
run_order cardwhyh3 blocked 8 "" 2 0 \
  $'# H3 why\n---\n\n**For:** the loop\n\n## Context\n\n### Why\nBecause the small heading says so.\n\n## Done criteria\n\n1. one\n'
has cardwhyh3 '^Why: Because the small heading says so\.$'
run_order cardwhyrule blocked 8 "" 2 0 \
  $'# Rule why\n---\n\nThe paragraph after the rule.\n\n## Done criteria\n\n1. one\n'
has cardwhyrule '^Why: The paragraph after the rule\.$'

# The PR body is the seven card lines, a blank line, then today's body unchanged.
mkdir -p "$T/ghbin"
cat > "$T/ghbin/gh" <<'EOF'
#!/usr/bin/env bash
# Stand-in for the GitHub CLI: write the arguments where the test can read them.
printf '%s\n' "$@" > "$GH_OUT"
EOF
chmod +x "$T/ghbin/gh"
setup; rm -f "$T/count" "$T/gh.out"
base=$(git -C "$T/repo" symbolic-ref --short HEAD)
set +e
rm -rf "$HOME/loop-logs/$(date +%Y%m%d)-order" "$T/claude"
env STUB_MODE=done STUB_COUNT="$T/count" CLAUDE_CONFIG_DIR="$T/claude" LOOP_ENGINE="$T/stub-engine" \
  LOOP_BASE="origin/$base" PATH="$T/ghbin:$PATH" GH_OUT="$T/gh.out" \
  bash "$H" "$T/repo" order.md 8 > "$T/logs/cardbody.log" 2>&1; rc=$?
set -e
commits=$(git -C "$T/repo" rev-list --count "origin/$base..HEAD")
ok=0
if [ -f "$T/gh.out" ]; then
  title=$(awk 'p{print; exit} /^--title$/{p=1}' "$T/gh.out")
  body=$(awk 'p{print} /^--body$/{p=1}' "$T/gh.out")
  want=$(printf '%s\n' \
    '## Order' \
    'Why: Append a line to out.txt' \
    'Proof: criteria: 2 pass, 0 fail, 0 unresolved of 2; tests: none read' \
    'Undo: NOT STATED' \
    'Size: files 1, lines +2 -0; gate files touched: none' \
    'Result: done; 2 iterations; 2,200 tokens; engine stub-engine' \
    'Review: (the reviewer fills this in before merging)' \
    '' \
    'Gate files touched: none')
  got=$(printf '%s\n' "$body" | head -9)
  if [ "$title" = 'loop: order [done]' ] && [ "$got" = "$want" ]; then ok=1; fi
fi
if [ "$rc" = 0 ] && [ "$commits" = 2 ] && [ "$ok" = 1 ]; then v=PASS; else v=FAIL; FAIL=1; fi
printf "%-10s PR body opens with the card lines, title unchanged  %s\n" cardbody "$v"

# ---- runner-calls-1: the harness records its commits and pull request, and
# reads its criteria from the base ------------------------------------------------
# Stand-ins for loop_run.py and outcomes.py: each appends its name and its arguments,
# one line per call, to one shared file so the order between them can be checked.
export CALLS="$T/calls"
cat > "$T/rec-run" <<'EOF'
import os, sys
with open(os.environ["CALLS"], "a") as f:
    f.write(" ".join(["recorder"] + sys.argv[1:]) + "\n")
EOF
cat > "$T/rec-outcomes" <<'EOF'
import os, sys
with open(os.environ["CALLS"], "a") as f:
    f.write(" ".join(["outcomes"] + sys.argv[1:]) + "\n")
sys.exit(int(os.environ.get("STUB_OUTCOMES_RC", "0")))
EOF
callhas() { if grep -q -- "$2" "$T/calls" 2>/dev/null; then v=PASS; else v=FAIL; FAIL=1; fi; printf "%-10s calls have '%s'  %s\n" "$1" "$2" "$v"; }
calllacks() { if grep -q -- "$2" "$T/calls" 2>/dev/null; then v=FAIL; FAIL=1; else v=PASS; fi; printf "%-10s calls lack '%s'  %s\n" "$1" "$2" "$v"; }
callcount() { local k; k=$(grep -c -- "$2" "$T/calls" 2>/dev/null || true); if [ "$k" = "$3" ]; then v=PASS; else v=FAIL; FAIL=1; fi; printf "%-10s calls matching '%s' %s want %s  %s\n" "$1" "$2" "$k" "$3" "$v"; }

# 1. reccommit: a done run records its two commits, iterations 1 then 2, full shas.
rm -f "$T/calls"
run reccommit done 8 "LOOP_RUN=$T/rec-run" 0 2
root=$(git -C "$T/repo" rev-list --max-parents=0 HEAD)
want_shas=$(git -C "$T/repo" rev-list --reverse "$root"..HEAD | tr '\n' ' ')
got_shas=$(grep '^recorder commit ' "$T/calls" 2>/dev/null | awk '{for (i=1;i<=NF;i++) if ($i=="--sha") print $(i+1)}' | tr '\n' ' ' || true)
got_iter=$(grep '^recorder commit ' "$T/calls" 2>/dev/null | awk '{for (i=1;i<=NF;i++) if ($i=="--iteration") print $(i+1)}' | tr '\n' ' ' || true)
ncom=$(grep -c '^recorder commit ' "$T/calls" 2>/dev/null || true)
lenok=1
for s in $got_shas; do [ "${#s}" = 40 ] || lenok=0; done
ok=0
if [ "$ncom" = 2 ] && [ "$got_iter" = "1 2 " ] && [ -n "$want_shas" ] && [ "$got_shas" = "$want_shas" ] && [ "$lenok" = 1 ]; then ok=1; fi
if [ "$ok" = 1 ]; then v=PASS; else v=FAIL; FAIL=1; fi
printf "%-10s two commit calls, iterations 1 then 2, shas match rev-list --reverse  %s\n" reccommit "$v"

# 2. reccommitnone: a blocked run commits nothing and records no commit.
rm -f "$T/calls"
run reccommitnone blocked 8 "LOOP_RUN=$T/rec-run" 2 0
calllacks reccommitnone '^recorder commit '

# 3-6. the pull request URL from gh is recorded only on a successful gh that prints one.
mkdir -p "$T/gh-url" "$T/gh-fail" "$T/gh-nourl"
cat > "$T/gh-url/gh" <<'EOF'
#!/usr/bin/env bash
printf 'a line of other text\n'
printf 'https://github.com/someone/thing/pull/12\n'
EOF
cat > "$T/gh-fail/gh" <<'EOF'
#!/usr/bin/env bash
printf 'https://github.com/someone/thing/pull/12\n'
exit 1
EOF
cat > "$T/gh-nourl/gh" <<'EOF'
#!/usr/bin/env bash
printf 'nothing like a pull request url\n'
EOF
chmod +x "$T/gh-url/gh" "$T/gh-fail/gh" "$T/gh-nourl/gh"

rm -f "$T/calls"
ghpath="$T/gh-url:$PATH"
run recpr done 8 "LOOP_NO_PR= PATH=$ghpath LOOP_RUN=$T/rec-run" 0 2
callcount recpr '^recorder pr ' 1
callhas recpr '^recorder pr .* --url https://github\.com/someone/thing/pull/12$'
has recpr 'a line of other text'

rm -f "$T/calls"
ghpath="$T/gh-fail:$PATH"
run recprfail done 8 "LOOP_NO_PR= PATH=$ghpath LOOP_RUN=$T/rec-run" 0 2
calllacks recprfail '^recorder pr '

rm -f "$T/calls"
ghpath="$T/gh-nourl:$PATH"
run recprnourl done 8 "LOOP_NO_PR= PATH=$ghpath LOOP_RUN=$T/rec-run" 0 2
calllacks recprnourl '^recorder pr '

rm -f "$T/calls"
ghpath="$T/gh-url:$PATH"
run recnopr done 8 "PATH=$ghpath LOOP_RUN=$T/rec-run" 0 2
calllacks recnopr '^recorder pr '

# 7. recoutcomes: outcomes reads the repo, then the recorder pushes; both in finish.
rm -f "$T/calls"
run recoutcomes done 8 "LOOP_RUN=$T/rec-run LOOP_OUTCOMES=$T/rec-outcomes" 0 2
ok=0
if [ "$(grep -c '^outcomes ' "$T/calls" 2>/dev/null || true)" = 1 ] && grep -qxF -- 'outcomes --repo repo' "$T/calls"; then ok=1; fi
if [ "$ok" = 1 ]; then v=PASS; else v=FAIL; FAIL=1; fi
printf "%-10s outcomes called once with exactly '--repo repo'  %s\n" recoutcomes "$v"
endln=$(grep -n '^recorder end ' "$T/calls" 2>/dev/null | head -1 | cut -d: -f1 || true)
outln=$(grep -n '^outcomes ' "$T/calls" 2>/dev/null | head -1 | cut -d: -f1 || true)
pushln=$(grep -n '^recorder push$' "$T/calls" 2>/dev/null | head -1 | cut -d: -f1 || true)
total=$(wc -l < "$T/calls" | tr -d ' ')
pushn=$(grep -c '^recorder push' "$T/calls" 2>/dev/null || true)
ok=0
if [ -n "$endln" ] && [ -n "$outln" ] && [ -n "$pushln" ] && [ "$endln" -lt "$outln" ] && [ "$outln" -lt "$pushln" ] && [ "$pushn" = 1 ] && [ "$pushln" = "$total" ]; then ok=1; fi
if [ "$ok" = 1 ]; then v=PASS; else v=FAIL; FAIL=1; fi
printf "%-10s outcomes between recorder end and push; push once and last  %s\n" recoutcomes "$v"
lr=$(grep -n '^=== LOOP_RESULT:' "$T/logs/recoutcomes.log" | head -1 | cut -d: -f1 || true)
ol=$(grep -n '^=== outcomes: reading ===$' "$T/logs/recoutcomes.log" | head -1 | cut -d: -f1 || true)
oln=$(grep -c '^=== outcomes: reading ===$' "$T/logs/recoutcomes.log" || true)
ok=0
if [ "$oln" = 1 ] && [ -n "$lr" ] && [ -n "$ol" ] && [ "$lr" -lt "$ol" ]; then ok=1; fi
if [ "$ok" = 1 ]; then v=PASS; else v=FAIL; FAIL=1; fi
printf "%-10s '=== outcomes: reading ===' once, after LOOP_RESULT  %s\n" recoutcomes "$v"

# 8. recoutcomes3: a non-zero outcomes exit changes nothing.
rm -f "$T/calls"
run recoutcomes3 done 8 "LOOP_RUN=$T/rec-run LOOP_OUTCOMES=$T/rec-outcomes STUB_OUTCOMES_RC=3" 0 2
callcount recoutcomes3 '^outcomes ' 1
callhas recoutcomes3 '^recorder push$'

# 9. recoutcomesblk: a blocked run still reads outcomes and pushes the totals.
rm -f "$T/calls"
run recoutcomesblk blocked 8 "LOOP_RUN=$T/rec-run LOOP_OUTCOMES=$T/rec-outcomes" 2 0
callcount recoutcomesblk '^outcomes ' 1
callhas recoutcomesblk '^recorder push$'

# 10. recoutcomesoff: with no outcomes file, neither outcomes nor push runs.
rm -f "$T/calls"
run recoutcomesoff done 8 "LOOP_RUN=$T/rec-run LOOP_OUTCOMES=$T/no-outcomes" 0 2
calllacks recoutcomesoff '^outcomes '
calllacks recoutcomesoff '^recorder push'
lacks recoutcomesoff '^=== outcomes: reading ===$'

# 11. critbase: the criteria count comes from the order as the base had it.
run critbase critbase 2 "" 4 2
has critbase '^=== criteria: 1 rows for 2 criteria ===$'

# An order with no '## Done criteria' heading is one criterion (older orders). The loop's
# version of this order dropped that default and the check crashed on such an order, so a
# finished run could never end done (review, 2026-12-27).
run_order critnohead fewrows 8 "" 0 1 \
  $'# Old order\nAppend a line to out.txt\n\n1. A numbered line that is not a criterion.\n'
has critnohead '^=== criteria: 1 rows, 1 pass, 0 fail, 0 unresolved ===$'

rm -rf "$HOME/loop-logs/$(date +%Y%m%d)-order.log" "$HOME/loop-logs/$(date +%Y%m%d)-order"
echo "logs: $T/logs"
[ "$FAIL" = 0 ] && echo "ALL PASS ($PENDING pending)" || { echo "FAILURES ($PENDING pending)"; exit 1; }
