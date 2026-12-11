#!/bin/sh
# The suite's parallel runner. `test/run.sh --parallel` (what
# scripts/harness/config.sh calls) and `test/run.sh --jobs N` stay a thin
# selector: they resolve the groups and re-exec this with them.
#
#   sh test/parallel.sh [--jobs N] <suite> <group>...
#
# One child per group - `sh <suite> <group>` - and at most N at a time. Each
# child writes its own log, so nothing interleaves. When every child has
# finished the logs are printed in the order the groups were given, which is
# `--list` order, and ONE summary line closes the report in the format the
# serial suite prints. The report is therefore the serial report, byte for byte:
# `--jobs 1` on the whole suite is the check for it.
#
# N: `--jobs` wins, then NORMA_TEST_JOBS, then a default that keeps the machine
# usable - min(4, cpus/2), lowered to cpus - floor(load1) when that is smaller.
# It is computed once, at the start, from the cpu count and the 1-minute load
# average: not a scheduler and not a cross-process lock. Several runs started at
# once each read the load before the others raise it, and can still
# oversubscribe the machine together. On an 8-core Mac with a load average of 2
# it is 4, with 6 it is 2, and with 9 it is 1.
#
# A child that exits without printing a summary line cannot have passed: it is
# named, counted as one failure, and whatever it printed is shown. INT, TERM and
# HUP - to this pid or to its whole process group - kill every child and every
# descendant still in its tree, and remove the logs. KILL cannot be trapped: the
# groups then run on and the logs stay. docs/04-testing.md has the table.
set -e

die() { printf 'norma test suite: %s\n' "$1" >&2; exit 2; }

JOBS=""
while [ $# -gt 0 ]; do
  case $1 in
    --jobs)
      [ $# -ge 2 ] || die "--jobs needs a value"
      JOBS=$2; shift 2 ;;
    --jobs=*) JOBS=${1#--jobs=}; shift ;;
    --) shift; break ;;
    -*) die "unknown option $1" ;;
    *) break ;;
  esac
done

[ $# -ge 2 ] || die "usage: sh test/parallel.sh [--jobs N] <suite> <group>..."
SUITE=$1; shift
[ -f "$SUITE" ] || die "$SUITE is not a file"

# A positive whole number, and nothing else: `--jobs 0` is a deadlock waiting to
# be written, and `--jobs -1` is not what anybody meant.
valid_jobs() {
  case $1 in ''|*[!0-9]*) return 1 ;; esac
  [ "$1" -ge 1 ]
}
if [ -n "$JOBS" ]; then
  valid_jobs "$JOBS" || die "--jobs takes a positive number, not '$JOBS'"
fi

# How many groups run at a time. Explicit flags first, then the environment,
# then the default - and the reason is printed, because a number nobody can
# explain is worth less than no number at all.
N=""
WHY=""
if [ -n "$JOBS" ]; then
  N=$JOBS; WHY="--jobs $JOBS"
elif [ -n "${NORMA_TEST_JOBS:-}" ]; then
  if valid_jobs "$NORMA_TEST_JOBS"; then
    N=$NORMA_TEST_JOBS; WHY="NORMA_TEST_JOBS=$NORMA_TEST_JOBS"
  else
    printf 'norma test suite: ignoring NORMA_TEST_JOBS=%s, it is not a positive number\n' \
      "$NORMA_TEST_JOBS" >&2
  fi
fi

# cpus, portably: getconf on anything that has it, sysctl on a Mac, 2 when the
# machine will not say.
cpus() {
  c_cpus=$(getconf _NPROCESSORS_ONLN 2>/dev/null) || c_cpus=""
  case $c_cpus in ''|*[!0-9]*|0) c_cpus="" ;; esac
  if [ -z "$c_cpus" ]; then
    c_cpus=$(sysctl -n hw.ncpu 2>/dev/null) || c_cpus=""
    case $c_cpus in ''|*[!0-9]*|0) c_cpus="" ;; esac
  fi
  if [ -z "$c_cpus" ]; then c_cpus=2; fi
  printf '%s\n' "$c_cpus"
}

# The 1-minute load average, from /proc on Linux, sysctl on a Mac, uptime
# anywhere else, and 0 - "nothing known is running" - when nobody answers.
load1() {
  l_one=""
  if [ -r /proc/loadavg ]; then
    l_one=$(cut -d' ' -f1 /proc/loadavg 2>/dev/null) || l_one=""
  fi
  if [ -z "$l_one" ]; then
    l_one=$(sysctl -n vm.loadavg 2>/dev/null | awk '{ print $2 }') || l_one=""
  fi
  if [ -z "$l_one" ]; then
    l_one=$(uptime 2>/dev/null \
      | awk -F'load averages?:' 'NF > 1 { split($2, a, " "); print a[1] }') || l_one=""
  fi
  case $l_one in ''|*[!0-9.]*) l_one=0 ;; esac
  printf '%s\n' "$l_one"
}

if [ -z "$N" ]; then
  CPUS=$(cpus)
  LOAD=$(load1)
  CAP=$((CPUS / 2))
  if [ "$CAP" -gt 4 ]; then CAP=4; fi
  if [ "$CAP" -lt 1 ]; then CAP=1; fi
  BUSY=${LOAD%%.*}
  if [ -z "$BUSY" ]; then BUSY=0; fi
  FREE=$((CPUS - BUSY))
  if [ "$FREE" -lt 1 ]; then FREE=1; fi
  N=$CAP
  if [ "$N" -gt "$FREE" ]; then N=$FREE; fi
  WHY="default: min(4, cpus/2) is $CAP with $CPUS cpus, and the 1-minute load average is $LOAD, so $N keeps the machine usable"
fi
if [ "$N" -lt 1 ]; then N=1; fi
NOUN=jobs
if [ "$N" -eq 1 ]; then NOUN=job; fi
printf 'norma test suite: %s %s at a time (%s)\n' "$N" "$NOUN" "$WHY" >&2

# The private directory every file below lives in: one log, one exit status and
# one pid per child, numbered, so the runner needs no arrays and no shell that
# is not POSIX.
TMPBASE=${TMPDIR:-/tmp}
case $TMPBASE in */) TMPBASE=${TMPBASE%/} ;; esac
RUN=$(mktemp -d "$TMPBASE/norma-suite.XXXXXX") \
  || die "cannot create a temporary directory under $TMPBASE"
launched=0

# The descendants of a pid, one level at a time, and then the pid itself: a
# group's child is a whole process tree - git, a gate, a sleep - and killing
# only the top of it leaves orphans behind.
children_of() {
  ps -A -o pid= -o ppid= 2>/dev/null | awk -v p="$1" '$2 == p { print $1 }'
}

kill_tree() {
  for kt_child in $(children_of "$1"); do
    kill_tree "$kt_child"
  done
  printf '%s\n' "$1" >> "$RUN/stopping"
  kill -TERM "$1" 2>/dev/null || :
}

# Every child still recorded, descendants first, then whatever ignored the TERM.
stop_children() {
  : > "$RUN/stopping"
  sc_i=0
  while [ "$sc_i" -lt "$launched" ]; do
    sc_i=$((sc_i + 1))
    sc_pid=""
    if [ -f "$RUN/pid.$sc_i" ]; then
      sc_pid=$(cat "$RUN/pid.$sc_i" 2>/dev/null) || sc_pid=""
    fi
    case ${sc_pid:-} in ''|*[!0-9]*) continue ;; esac
    kill_tree "$sc_pid"
  done
  sleep 0.1
  while read -r sc_pid; do
    case ${sc_pid:-} in ''|*[!0-9]*) continue ;; esac
    kill -KILL "$sc_pid" 2>/dev/null || :
  done < "$RUN/stopping"
  wait 2>/dev/null || :
}

stop_and_exit() {
  trap '' INT TERM HUP
  stop_children
  rm -rf "$RUN"
  exit "$1"
}
trap 'stop_and_exit 130' INT
trap 'stop_and_exit 143' TERM
trap 'stop_and_exit 129' HUP

TOTAL=0
for pg in "$@"; do
  TOTAL=$((TOTAL + 1))
  printf '%s\n' "$pg" > "$RUN/group.$TOTAL"
done

# How many children are still running: they are the ones whose pid file has not
# been reaped away yet.
running() {
  rn_i=0
  rn_n=0
  while [ "$rn_i" -lt "$launched" ]; do
    rn_i=$((rn_i + 1))
    if [ -f "$RUN/pid.$rn_i" ]; then rn_n=$((rn_n + 1)); fi
  done
  printf '%s\n' "$rn_n"
}

finished=0
while [ "$finished" -lt "$TOTAL" ]; do
  while [ "$launched" -lt "$TOTAL" ] && [ "$(running)" -lt "$N" ]; do
    launched=$((launched + 1))
    pg=$(cat "$RUN/group.$launched")
    # stdin is /dev/null so two groups can never fight over the terminal, and
    # the status is written by the wrapper, not by the group: `set -e` would end
    # the wrapper on a failing group before it could record anything, so the
    # group's status is captured rather than inherited.
    (
      pg_rc=0
      sh "$SUITE" "$pg" > "$RUN/log.$launched" 2>&1 < /dev/null || pg_rc=$?
      echo "$pg_rc" > "$RUN/rc.$launched"
    ) &
    echo $! > "$RUN/pid.$launched"
  done

  sleep 0.1
  i=0
  while [ "$i" -lt "$launched" ]; do
    i=$((i + 1))
    if [ ! -f "$RUN/pid.$i" ]; then continue; fi
    wp=$(cat "$RUN/pid.$i" 2>/dev/null) || wp=""
    case ${wp:-} in ''|*[!0-9]*) continue ;; esac
    if [ -f "$RUN/rc.$i" ]; then
      wait "$wp" 2>/dev/null || :
      rm -f "$RUN/pid.$i"
      finished=$((finished + 1))
      continue
    fi
    # No status yet: is the child still there? `kill -0` is the portable
    # question, and the shell reaps a dead child before it can linger as a
    # zombie, so a pid it can no longer signal is a pid that is done - without
    # having said how. Waiting on it forever is the one thing not to do.
    if ! kill -0 "$wp" 2>/dev/null; then
      wait "$wp" 2>/dev/null || :
      printf '?\n' > "$RUN/rc.$i"
      rm -f "$RUN/pid.$i"
      finished=$((finished + 1))
    fi
  done
done

# One group's log without the summary line it closed itself with, and without
# the blank line the serial suite prints before that summary: what is left is
# exactly what the group showed in a serial run.
strip_log() {
  awk '
    /^[0-9]+ passed, [0-9]+ failed$/ { last = NR }
    { line[NR] = $0 }
    END {
      for (i = 1; i <= NR; i++) {
        if (i == last) continue
        if (last > 1 && i == last - 1 && line[i] == "") continue
        print line[i]
      }
    }' "$1"
}

pass=0
fail=0
bad=0
i=0
while [ "$i" -lt "$TOTAL" ]; do
  i=$((i + 1))
  pg=$(cat "$RUN/group.$i")
  rc=""
  if [ -f "$RUN/rc.$i" ]; then rc=$(cat "$RUN/rc.$i" 2>/dev/null) || rc=""; fi
  sum=""
  if [ -f "$RUN/log.$i" ]; then
    sum=$(awk '/^[0-9]+ passed, [0-9]+ failed$/ { s = $0 } END { print s }' "$RUN/log.$i")
  fi
  if [ -z "$sum" ]; then
    if [ -f "$RUN/log.$i" ]; then strip_log "$RUN/log.$i"; fi
    printf '  FAIL  %s ended without a summary line (exit %s)\n' "$pg" "${rc:-none}"
    fail=$((fail + 1))
    bad=1
    continue
  fi
  strip_log "$RUN/log.$i"
  p=${sum%% passed, *}
  f=${sum##*, }
  f=${f% failed}
  pass=$((pass + p))
  fail=$((fail + f))
  if [ "$rc" != "0" ] || [ "$f" -gt 0 ]; then bad=1; fi
done

echo ""
printf '%s passed, %s failed\n' "$pass" "$fail"
rm -rf "$RUN"
trap - INT TERM HUP
if [ "$bad" -ne 0 ] || [ "$fail" -ne 0 ]; then exit 1; fi
exit 0
