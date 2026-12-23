#!/bin/sh
# The harness test suite. One place: the gate is the same file in every project,
# so its behaviour is tested here instead of being re-tested per repository.
#
#   test/run.sh
#
# Every test runs against a throwaway git repository with a stub stack adapter,
# so nothing here depends on a toolchain being installed.
set -e

HOME_DIR=$(cd "$(dirname "$0")/.." && pwd)
NORMA=$HOME_DIR/bin/norma
pass=0
fail=0

# selector, trusted and reuse run their gates under more than one shell, each
# setting VSH for its own call. One the caller exported would pick the shell for
# every group that does not, so it is dropped here.
unset VSH

ok() { pass=$((pass + 1)); printf '  ok    %s\n' "$1"; }
no() { fail=$((fail + 1)); printf '  FAIL  %s\n        %s\n' "$1" "$2"; }

assert_eq() {
  if [ "$2" = "$3" ]; then ok "$1"; else no "$1" "expected '$3', got '$2'"; fi
}
assert_has() {
  case $2 in
    *"$3"*) ok "$1" ;;
    *) no "$1" "output does not contain '$3'" ;;
  esac
}
assert_no() {
  case $2 in
    *"$3"*) no "$1" "output should not contain '$3'" ;;
    *) ok "$1" ;;
  esac
}
assert_file() { if [ -e "$2" ]; then ok "$1"; else no "$1" "$2 does not exist"; fi; }
assert_nofile() { if [ -e "$2" ]; then no "$1" "$2 should not exist"; else ok "$1"; fi; }

# Creates a throwaway repository and MOVES INTO IT, setting $R.
# It must not run in a command substitution: the cd would happen in a subshell
# and every later command would land in the harness repository instead.
new_repo() {
  cd "$HOME_DIR"
  R=$(mktemp -d)
  cd "$R"
  # `-b master` explicitly, not the machine default. Half a dozen assertions in
  # this suite name `master` as the default branch, and the first CI run said so:
  # the runner had `init.defaultBranch=main` and the hook refused naming `main`,
  # correctly. It was the suite that took the git config of whoever runs it for
  # granted.
  git init -q -b master
  git config user.email t@example.com
  git config user.name Test
  git config commit.gpgsign false
  echo seed > README.md
  git add .
  git commit -qm seed
}

done_repo() {
  cd "$HOME_DIR"
  if [ -n "$R" ]; then rm -rf "$R"; fi
  R=""
}

with_gate() {
  mkdir -p scripts/harness
  cp "$HOME_DIR/core/verify" scripts/harness/verify
  chmod +x scripts/harness/verify
  cp "$HOME_DIR/test/fixtures/config.sh" scripts/harness/config.sh
}

# Commits the gate and its config as they are, with no hook: since 0.29.0 a change
# to scripts/harness/ needs the full suite, so a test about --docs-only starts from
# a harness that is already part of the history rather than part of the change.
gate_committed() {
  git add scripts/harness
  [ ! -f .gitignore ] || git add .gitignore
  git -c core.hooksPath=/dev/null commit -qm gate
}

# Sets one list in config.sh in place, as a project writes it: one literal,
# double-quoted line. A second assignment appended below the first is refused
# since 0.29.0 - the hook would read both and the gate only the last.
set_list() {
  sed "s|^$1=.*|$1=\"$2\"|" scripts/harness/config.sh > scripts/harness/config.new
  mv scripts/harness/config.new scripts/harness/config.sh
  grep -q "^$1=" scripts/harness/config.sh || printf '%s="%s"\n' "$1" "$2" >> scripts/harness/config.sh
}

with_run() {
  mkdir -p scripts/harness
  cp "$HOME_DIR/core/run" scripts/harness/run
  chmod +x scripts/harness/run
}

# run the run context, capturing stdout+stderr and the exit code
ctx() {
  set +e
  OUT=$(sh scripts/harness/run "$@" 2>&1)
  RC=$?
  set -e
}

# run the gate, capturing stdout+stderr and the exit code. VSH picks the shell
# that runs it: the selector's tests run under dash too, where it exists.
gate() {
  set +e
  OUT=$(${VSH:-sh} scripts/harness/verify "$@" 2>&1)
  RC=$?
  set -e
}

# A field of the v2 stamp, or nothing. Defined here because the stamp sections
# are not the only ones that read a stamp: the hook, the selector and reuse do.
stamp_field() { sed -n "s/^$1=//p" .harness/stamp; }

# A git that fails one subcommand and passes every other through, put first on
# PATH. It lives under .git so it is never part of the tree being identified.
# The stamp's refusal tests and the lifecycle's interruption tests both use it.
fake_git() {
  mkdir -p "$R/.git/fakebin"
  REAL_GIT=$(command -v git)
  cat > "$R/.git/fakebin/git" <<FAKE
#!/bin/sh
$1
exec "$REAL_GIT" "\$@"
FAKE
  chmod +x "$R/.git/fakebin/git"
}

# Waits up to ten seconds for a file to appear, so a test that races a background
# run fails instead of hanging the suite. The lifecycle and reuse both wait.
wait_for() {
  wait_n=0
  while [ ! -e "$1" ] && [ "$wait_n" -lt 100 ]; do sleep 0.1; wait_n=$((wait_n + 1)); done
}

# A submodule set to `ignore = all` is skipped by `git add -A`; the identity
# still records the commit checked out in it, which is what the tests ran on.
# A repository to use as one, with two commits so its checkout can move.
sub_source() {
  SM=$(mktemp -d)
  git -C "$SM" init -q -b main
  git -C "$SM" config user.email t@example.com
  git -C "$SM" config user.name Test
  git -C "$SM" config commit.gpgsign false
  echo 1 > "$SM/f"
  git -C "$SM" add f
  git -C "$SM" commit -qm one
  git -C "$SM" commit -q --allow-empty -m two
}
# Adds it at m, checked out at its first commit, ignored by every diff, and
# commits that with no hook armed. The stamp, the hook and the selector all need
# a submodule the identity has to look inside.
with_ignored_submodule() {
  sub_source
  git -c protocol.file.allow=always submodule add -q "$SM" m >/dev/null 2>&1
  git -C m checkout -q HEAD~1
  git add m
  git config -f .gitmodules submodule.m.ignore all
  git add .gitmodules
  git -c core.hooksPath=/dev/null commit -qm submodule
}

# Commits through the hook, capturing its output and git's exit code. The hook,
# the selector and the trusted read all commit through the real hook.
commit() {
  set +e
  OUT=$(git commit -q "$@" 2>&1)
  RC=$?
  set -e
}

# Copies land and the stub config into a repository and gives it a remote, the
# setup every land test starts from. The skill library reads the template through
# land too, so it lives here and not with the land section.
with_land() {
  mkdir -p scripts/harness
  cp "$HOME_DIR/core/land" scripts/harness/land
  chmod +x scripts/harness/land
  cp "$HOME_DIR/test/fixtures/config.sh" scripts/harness/config.sh
  git remote add origin git@github.com:me/app.git
}

# The section groups, in file order. Every test belongs to exactly one, and the
# `partition` group checks that a guard exists for each name `--list` prints.
SUITE_GROUPS="gate stamp lifecycle contract run records clock floor hook selector trusted reuse hidden hookcheck land install profiles start skills upgrade doctor installsh partition"

# The long groups run in parts under --parallel, one child each: a shell pass
# (`selector/dash`), or a section of land (`land/2`). A section is cut where the
# behaviour under test changes, and every test makes its own repository, so no part
# needs another; what two of them share is defined ahead of both. A group's own
# name runs every part.
PART=""
part() { [ "${PART:-$1}" = "$1" ]; }
parts_of() {
  case $1 in
    selector|trusted|reuse)
      echo sh
      if command -v dash >/dev/null 2>&1; then echo dash; fi ;;
    land) printf '%s\n' 1 2 3 4 ;;
  esac
}

# Empty means everything runs. Otherwise it holds the selected names padded with
# spaces, so one `case` answers "was this group asked for" without word splitting.
SELECTED=""
list_only=0
# Off by default: `./test/run.sh` is the serial suite it has always been.
# `--parallel` and `--jobs N` hand the groups to test/parallel.sh instead.
parallel=0
JOBS=""
jobs_given=0
jobs_awaiting=0
for arg in "$@"; do
  if [ "$jobs_awaiting" -eq 1 ]; then JOBS=$arg; jobs_awaiting=0; continue; fi
  case $arg in
    --list) list_only=1 ;;
    --parallel) parallel=1 ;;
    --jobs) jobs_awaiting=1; jobs_given=1 ;;
    --jobs=*) JOBS=${arg#--jobs=}; jobs_given=1 ;;
    '')
      printf 'norma test suite: empty group name\n' >&2
      printf 'groups: %s\n' "$SUITE_GROUPS" >&2
      exit 2 ;;
    */*)
      PART=${arg#*/}; arg=${arg%%/*}; valid=0
      for cand in $(parts_of "$arg"); do
        if [ "$cand" = "$PART" ]; then valid=1; fi
      done
      if [ "$valid" -eq 0 ] || [ "$#" -ne 1 ]; then
        printf 'norma test suite: %s/%s is not one part of a group, named alone\n' "$arg" "$PART" >&2
        exit 2
      fi
      SELECTED=" $arg " ;;
    *)
      # Exact name only: a padded-substring test would accept "gate stamp" as
      # one argument, because the two names are adjacent in the padded list.
      valid=0
      for cand in $SUITE_GROUPS; do
        if [ "$cand" = "$arg" ]; then valid=1; break; fi
      done
      if [ "$valid" -eq 0 ]; then
        printf 'norma test suite: unknown group %s\n' "$arg" >&2
        printf 'groups: %s\n' "$SUITE_GROUPS" >&2
        exit 2
      fi
      case "$SELECTED" in
        *" $arg "*) ;;
        *) SELECTED="$SELECTED $arg " ;;
      esac ;;
  esac
done

if [ "$jobs_awaiting" -eq 1 ]; then
  printf 'norma test suite: --jobs needs a value\n' >&2
  exit 2
fi
if [ "$jobs_given" -eq 1 ]; then
  case $JOBS in ''|*[!0-9]*) valid=0 ;; *) valid=1 ;; esac
  if [ "$valid" -eq 1 ] && [ "$JOBS" -lt 1 ]; then valid=0; fi
  if [ "$valid" -eq 0 ]; then
    printf "norma test suite: --jobs takes a positive number, not '%s'\n" "$JOBS" >&2
    exit 2
  fi
  parallel=1
fi

if [ "$list_only" -eq 1 ]; then
  if [ "$#" -ne 1 ]; then
    printf 'norma test suite: --list takes no other argument\n' >&2
    exit 2
  fi
  printf '%s\n' $SUITE_GROUPS
  exit 0
fi

# True when everything runs, or when group $1 was named on the command line.
want() {
  if [ -z "$SELECTED" ]; then return 0; fi
  case "$SELECTED" in
    *" $1 "*) return 0 ;;
  esac
  return 1
}

# True when everything runs, or when any of the named groups was asked for. The
# selector and trusted groups share one suite function, so either one runs it.
groups_selected() {
  if [ -z "$SELECTED" ]; then return 0; fi
  for gs_name in "$@"; do
    case "$SELECTED" in
      *" $gs_name "*) return 0 ;;
    esac
  done
  return 1
}

# --------------------------------------------------------- the parallel runner
# The groups selected, in `--list` order, one child each and bounded: the whole
# work lives in test/parallel.sh, so this file still owns only what to run and
# the report stays the serial one. With no flag none of this is reached.
if [ "$parallel" -eq 1 ]; then
  PGROUPS=""
  for pg in $SUITE_GROUPS; do
    if ! want "$pg"; then continue; fi
    pg_parts=$(parts_of "$pg")
    if [ -z "$pg_parts" ]; then PGROUPS="$PGROUPS $pg"; fi
    for pg_part in $pg_parts; do PGROUPS="$PGROUPS $pg/$pg_part"; done
  done
  # The longest first, so none of them is left to run alone at the end. Only the
  # order the work starts in: the report keeps `--list` order.
  set -- --first "hook land selector reuse trusted" "$HOME_DIR/test/run.sh" $PGROUPS
  if [ -n "$JOBS" ]; then set -- --jobs "$JOBS" "$@"; fi
  exec sh "$HOME_DIR/test/parallel.sh" "$@"
fi

if want gate; then
# ---------------------------------------------------------------- the gate ----
echo "the verification gate"

new_repo; with_gate
gate
assert_eq "refuses to run without a test target" "$RC" 2
assert_has "explains what to name" "$OUT" "name the tests that touch this task"
assert_nofile "a refused run leaves no stamp" .harness/stamp
done_repo

new_repo; with_gate
mkdir -p src && echo 'x' > src/probe.ts
gate --docs-only
assert_eq "--docs-only refuses an untracked code file" "$RC" 2
assert_has "names the offending file" "$OUT" "src/probe.ts"
assert_nofile "and leaves no stamp" .harness/stamp
done_repo

new_repo; with_gate
mkdir -p spec && echo 'x' > spec/probe.ts
gate --docs-only
assert_eq "--docs-only refuses every declared code path" "$RC" 2
done_repo

# HARNESS_CODE_PATHS was matched as a directory prefix only, so a code file living
# at the repository root could never be one - the Go profile carried that as a
# known wart, and a consumer's compose file walked into it: a change that can take
# the whole lab down passed --docs-only without running a test.
new_repo; with_gate
set_list HARNESS_CODE_PATHS "src spec compose.lab.yaml"
echo 'services: {}' > compose.lab.yaml
gate --docs-only
assert_eq "a declared file at the root is code too" "$RC" 2
assert_has "and it is named" "$OUT" "compose.lab.yaml"
done_repo

# The same entry must not start matching things that merely look like it: the dot
# is a literal, not a wildcard.
new_repo; with_gate
set_list HARNESS_CODE_PATHS "src spec compose.lab.yaml"
gate_committed
echo 'x' > composeXlabYyaml
gate --docs-only
assert_eq "but a name that only resembles it is not" "$RC" 0
done_repo

# A directory entry keeps behaving as a prefix, which is what every profile ships.
new_repo; with_gate; gate_committed
mkdir -p srcery && echo 'x' > srcery/thing.ts
gate --docs-only
assert_eq "and a directory whose name merely starts with one is not code" "$RC" 0
done_repo

# An entry is a path, not a pattern, so every regex metacharacter in it is a
# literal. Unescaped, `app+` failed both ways at once: the real app+/ was not
# code, and an unrelated apppp/ was.
new_repo; with_gate
set_list HARNESS_CODE_PATHS "app+"
gate_committed
mkdir -p apppp && echo 'x' > apppp/thing.ts
gate --docs-only
assert_eq "a '+' in an entry is a literal, not a quantifier" "$RC" 0
mkdir -p 'app+' && echo 'x' > 'app+/thing.ts'
gate --docs-only
assert_eq "and the directory it actually names is code" "$RC" 2
assert_has "named as written" "$OUT" "app+/thing.ts"
done_repo

# Pinning the reading, because a review called it a regression and it is not: an
# entry names a path that holds code, and a path is a file or a directory. Both
# cannot exist at once, so a bare file of that name is only reachable when the
# directory the entry meant is absent - a config pointing at nothing. Refusing
# there is the safe direction: it costs a test run, it never lets code through.
new_repo; with_gate
echo 'not really code' > spec
gate --docs-only
assert_eq "a declared name that turns out to be a file is code as well" "$RC" 2
done_repo

new_repo; with_gate
mkdir -p src && echo 'x' > src/staged.ts && git add src/staged.ts
gate --docs-only
assert_eq "staging a code file does not hide it" "$RC" 2
assert_has "and it is named" "$OUT" "src/staged.ts"
done_repo

new_repo; with_gate; gate_committed
mkdir -p docs && echo '# d' > docs/note.md
gate --docs-only
assert_eq "--docs-only passes when no code is involved" "$RC" 0
assert_has "runs the static gates" "$OUT" "STUB gates"
assert_no "and selects no tests" "$OUT" "STUB selected"
assert_file "stamping the run" .harness/stamp
assert_has "the stamp says docs-only" "$(cat .harness/stamp)" "docs-only"
done_repo

new_repo; with_gate; gate_committed
git switch -q -c phase-42-example
echo '# log' > CHANGELOG.md
gate --docs-only
assert_has "the stamp records the branch" "$(cat .harness/stamp)" "phase-42-example"
done_repo

new_repo; with_gate
gate spec/thing.test.ts another/target
assert_eq "a named target runs" "$RC" 0
assert_has "the selection reaches the runner verbatim" "$OUT" "STUB selected: spec/thing.test.ts another/target"
assert_has "the stamp records the selection" "$(cat .harness/stamp)" "spec/thing.test.ts another/target"
done_repo

new_repo; with_gate
gate --full
assert_eq "--full runs" "$RC" 0
assert_has "--full announces itself so the report justifies it" "$OUT" "FULL SUITE"
assert_has "and runs the whole suite" "$OUT" "STUB all"
done_repo

new_repo; with_gate
mkdir -p docs src
echo '# d' > docs/note.md
echo 'x' > src/wip.ts
git add docs/note.md
gate --docs-only
assert_eq "--docs-only judges the staged change, not an unrelated dirty tree" "$RC" 0
assert_has "and says so" "$OUT" "docs-only change"
done_repo

new_repo; with_gate
mkdir -p docs src
echo '# d' > docs/note.md
echo 'x' > src/wip.ts
git add docs/note.md src/wip.ts
gate --docs-only
assert_eq "but refuses the moment the code itself is staged" "$RC" 2
assert_has "naming it" "$OUT" "src/wip.ts"
done_repo

# The verdict is the command's exit status, and nothing in between may change it.
# Measured on 17-sep-2026 in a consumer: `rtk pnpm typecheck` exited 0 where
# `pnpm typecheck` exited 1, so verification passed with the typecheck broken, the
# hook let the commit through and the failure showed up in CI a minute later. A
# wrapper that trims the output has no say in whether something passed. A fake
# `rtk` that always exits 0 simulates it here: if the gate consulted it, this test
# would go green with the command failing.
new_repo; with_gate
cat > scripts/harness/config.sh <<'CFG'
HARNESS_CODE_PATHS="src spec"
harness_gates() { run sh -c 'exit 1'; }
harness_test_selected() { echo "STUB selected: $*"; }
harness_test_all() { echo "STUB all"; }
CFG
mkdir -p "$R/fake-bin"
printf '#!/bin/sh\nexit 0\n' > "$R/fake-bin/rtk"
chmod +x "$R/fake-bin/rtk"
OLD_PATH=$PATH
PATH="$R/fake-bin:$PATH"
gate src
PATH=$OLD_PATH
assert_eq "a failing gate command fails the run although the wrapper reports success" "$RC" 1
assert_nofile "and a failed gate leaves no stamp" .harness/stamp
done_repo

fi # want gate
if want stamp; then
# ---------------------------------------------- the stamp names a tree (P1) ----
echo ""
echo "the stamp names the tree it verified"

faked_gate() {
  set +e
  OUT=$(PATH="$R/.git/fakebin:$PATH" sh scripts/harness/verify "$@" 2>&1)
  RC=$?
  set -e
}

new_repo; with_gate; with_run
printf '.harness/\n' > .gitignore
git switch -qc p1-demo
sh scripts/harness/run start p1-demo >/dev/null
mkdir -p src && echo 'export const a = 1;' > src/a.ts
printf '2026-01-01 10:00:00 | p1-demo | old\n' > .harness/verified
gate unit other/target
assert_eq "a verification passes and stamps" "$RC" 0
assert_eq "the stamp is v2" "$(head -n 1 .harness/stamp)" "norma.stamp/2"
TREE=$(stamp_field tree)
assert_eq "it names the tree of every non-ignored file, untracked included" \
  "$TREE" "$(git add -A && git write-tree)"
assert_eq "the evidence of a run that ran its tests is that same tree" "$(stamp_field evidence)" "$TREE"
assert_eq "the branch is recorded" "$(stamp_field branch)" "p1-demo"
assert_eq "so is the mode" "$(stamp_field mode)" "selected"
assert_eq "one target per line" "$(stamp_field target | paste -sd, -)" "unit,other/target"
assert_eq "and the selection on one" "$(stamp_field selection)" "unit other/target"
assert_eq "the base is where this branch left the default one" \
  "$(stamp_field base)" "$(git merge-base master HEAD)"
assert_has "the run it belongs to" "$(stamp_field run_id)" "nr_"
assert_has "the time, in UTC" "$(stamp_field at)" "Z"
assert_has "the event carries the same tree" "$(cat .harness/run-events.jsonl)" "\"tree\": \"$TREE\""
assert_has "and the same base" "$(cat .harness/run-events.jsonl)" "\"base\": \"$(stamp_field base)\""
assert_nofile "a v2 run removes the 0.28.0 stamp" .harness/verified
assert_has "it says what the identity does not cover" "$OUT" "Not: ignored files"
assert_has "down to the cases a tree cannot see" "$OUT" "nested repository"
done_repo

# The profile names the gate's own decision, in --explain and in the stamp: checks
# where the outcome is docs-only, scoped for a selection, full for the suite.
new_repo; with_gate
printf '.harness/\n' > .gitignore
echo 'harness_select() { echo spec/a.test.ts; }' >> scripts/harness/config.sh
gate_committed
git switch -qc feature
echo notes > notes.md
gate --explain
assert_has "--explain names a docs-only outcome checks" "$OUT" "harness: profile: checks - the docs-only outcome"
gate --docs-only
assert_eq "a docs-only stamp records profile checks" "$(stamp_field profile)" "checks"
mkdir -p src && echo 'export const a = 1;' > src/a.ts
gate --explain
assert_has "--explain names a selection scoped" "$OUT" "harness: profile: scoped - the 1 target(s) the selection computed"
assert_has "after the selection it names" "$OUT" "harness: selection: spec/a.test.ts"
gate --changed
assert_eq "a --changed stamp records profile scoped" "$(stamp_field profile)" "scoped"
gate unit
assert_eq "so does a named run" "$(stamp_field profile)" "scoped"
gate --full
assert_eq "a --full stamp records profile full" "$(stamp_field profile)" "full"
assert_eq "the profile is one line of the stamp" "$(grep -c '^profile=' .harness/stamp)" "1"
echo '# policy' >> scripts/harness/config.sh
gate --explain
assert_has "--explain names a mandatory trigger full" "$OUT" "harness: profile: full - FULL scripts/harness/config.sh, a mandatory trigger"
gate unit
assert_eq "a named run the trigger widens to the suite records full" "$(stamp_field profile)" "full"
assert_eq "as its mode does" "$(stamp_field mode)" "full"
done_repo

# With no selector nothing defines what the change requires, so the suite is: the
# name --explain prints is full, while a named run is still recorded as what it ran.
new_repo; with_gate
printf '.harness/\n' > .gitignore
gate_committed
git switch -qc feature
mkdir -p src && echo 'export const a = 1;' > src/a.ts
gate --explain
assert_has "--explain with no selector names a selection none" "$OUT" "harness: selection: none - no selector is enabled"
assert_has "and the profile the whole suite it requires" "$OUT" "harness: profile: full - no selector enabled"
assert_has "not the named run the line still explains" "$OUT" "runs what it names and --full the suite"
gate unit
assert_eq "a named run with no selector records what it ran" "$(stamp_field profile)" "scoped"
assert_eq "and its mode" "$(stamp_field mode)" "selected"
done_repo

# config.sh runs in the gate's shell, so a test that changes directory without a
# subshell - common in a monorepo - must not move where the identity is computed.
new_repo; with_gate
mkdir -p src
cat > scripts/harness/config.sh <<'CFG'
HARNESS_CODE_PATHS="src spec"
harness_gates() { echo "STUB gates"; }
harness_test_selected() { cd src; }
harness_test_all() { :; }
CFG
gate unit
assert_eq "a test that leaves the cwd elsewhere does not break the identity" "$RC" 0
assert_file "and the run stamps" .harness/stamp
done_repo

new_repo; with_gate; gate_committed
gate --full
assert_eq "--full is recorded as full" "$(stamp_field mode)" "full"
assert_eq "with its reason" "$(stamp_field selection)" "FULL --full"
assert_eq "and no target line" "$(grep -c '^target=' .harness/stamp)" "0"
assert_eq "with no run context, run_id is a dash" "$(stamp_field run_id)" "-"
gate --docs-only
assert_eq "--docs-only is recorded as docs-only" "$(stamp_field mode)" "docs-only"
assert_eq "and no target line either" "$(grep -c '^target=' .harness/stamp)" "0"
done_repo

new_repo; with_gate
git branch -qm master trunk
gate unit
assert_eq "with no default branch to compare with, the base is a dash" "$(stamp_field base)" "-"
done_repo

new_repo; with_gate
git switch -q --detach
gate unit
assert_eq "a detached head is recorded as HEAD" "$(stamp_field branch)" "HEAD"
done_repo

new_repo; with_gate; with_run
git switch -qc p1-demo
sh scripts/harness/run start p1-demo >/dev/null
cat > scripts/harness/config.sh <<'CFG'
HARNESS_CODE_PATHS="src spec"
harness_gates() { echo "STUB gates"; }
harness_test_selected() { echo 'changed by a test' >> README.md; }
harness_test_all() { echo "STUB all"; }
CFG
gate unit
assert_eq "a test that writes a tracked file fails the verification" "$RC" 1
assert_has "saying the tree changed" "$OUT" "the tree changed while it was being verified"
assert_has "naming what was written" "$OUT" "  README.md"
assert_nofile "and nothing is stamped" .harness/stamp
assert_has "the event says why" "$(cat .harness/run-events.jsonl)" '"reason": "tree_changed"'
assert_has "as a failure" "$(cat .harness/run-events.jsonl)" '"outcome": "fail"'
done_repo

new_repo; with_gate
cat > scripts/harness/config.sh <<'CFG'
HARNESS_CODE_PATHS="src spec"
harness_gates() { mkdir -p out; echo report > out/junit.xml; }
harness_test_selected() { :; }
harness_test_all() { :; }
CFG
gate_committed
gate --docs-only
assert_eq "a gate that leaves a non-ignored file fails a docs-only run too" "$RC" 1
assert_has "naming it" "$OUT" "out/junit.xml"
assert_nofile "with no stamp" .harness/stamp
printf 'out/\n' > .gitignore
gate --docs-only
assert_eq "the same file, ignored, is not part of the tree" "$RC" 0
assert_file "and the run stamps" .harness/stamp
done_repo

new_repo; with_gate; with_run
git switch -qc p1-demo
sh scripts/harness/run start p1-demo >/dev/null
gate unit
fake_git 'case " $* " in *" write-tree "*) echo "fatal: simulated" >&2; exit 128 ;; esac'
faked_gate unit
assert_eq "an identity that cannot be computed is exit 2" "$RC" 2
assert_has "saying so" "$OUT" "could not compute the identity"
assert_nofile "no stamp - the one before it is gone too" .harness/stamp
assert_nofile "and no fallback to file times" .harness/verified
assert_has "the event says why" "$(tail -n 1 .harness/run-events.jsonl)" '"reason": "identity"'
assert_no "and the tests never ran" "$OUT" "STUB selected"
done_repo

new_repo; with_gate
fake_git 'case " $* " in *" write-tree "*)
  if [ -f "$0.once" ]; then echo "fatal: simulated" >&2; exit 128; fi
  : > "$0.once" ;;
esac'
faked_gate unit
assert_eq "an identity that fails after the tests is exit 2 as well" "$RC" 2
assert_has "after they ran" "$OUT" "STUB selected"
assert_nofile "with no stamp" .harness/stamp
done_repo

D=$(mktemp -d)
mkdir -p "$D/scripts/harness"
cp "$HOME_DIR/core/verify" "$D/scripts/harness/verify"
cp "$HOME_DIR/test/fixtures/config.sh" "$D/scripts/harness/config.sh"
set +e
OUT=$(sh "$D/scripts/harness/verify" unit 2>&1); RC=$?
set -e
assert_eq "outside a git checkout the gate refuses" "$RC" 2
assert_has "saying why" "$OUT" "not a git checkout"
assert_nofile "and stamps nothing" "$D/.harness/stamp"
rm -rf "$D"

R=$(mktemp -d)
cd "$R"
git init -q -b master
git config user.email t@example.com
git config user.name Test
with_gate
printf '.harness/\n' > .gitignore
mkdir -p src && echo 'x' > src/a.ts
gate unit
assert_eq "a fresh repository with no index and no commit verifies" "$RC" 0
assert_eq "and its identity is the tree of what is there" "$(stamp_field tree)" "$(git add -A && git write-tree)"
assert_eq "with no base" "$(stamp_field base)" "-"
done_repo

# Two worktrees: each has its own .harness/ and computes its identity in a
# temporary index beside its own index, under its own git dir.
new_repo; with_gate
printf '.harness/\n' > .gitignore
git add . && git commit -qm harness
git switch -qc main-side
fake_git 'case " $* " in *" add -A "*) printf "%s\n" "$GIT_INDEX_FILE" >> "$0.log" ;; esac'
WT="$R.wt"
git worktree add -q "$WT" -b wt-side
faked_gate unit
(cd "$WT" && echo 'only here' > extra.txt && PATH="$R/.git/fakebin:$PATH" sh scripts/harness/verify unit >/dev/null 2>&1)
assert_eq "the worktree has its own stamp" "$(sed -n 's/^branch=//p' "$WT/.harness/stamp")" "wt-side"
assert_eq "and the main checkout keeps its own" "$(stamp_field branch)" "main-side"
assert_no "naming different trees" "$(stamp_field tree)" "$(sed -n 's/^tree=//p' "$WT/.harness/stamp")"
assert_has "the worktree's temporary index lives under its own git dir" \
  "$(tail -n 1 "$R/.git/fakebin/git.log")" "/.git/worktrees/"
assert_no "and the main one's does not" "$(head -n 1 "$R/.git/fakebin/git.log")" "/worktrees/"
assert_has "it sits beside the real index" "$(head -n 1 "$R/.git/fakebin/git.log")" "/.git/norma-index."
git worktree remove --force "$WT"
rm -rf "$WT"
done_repo

# Racy git: an entry written in the same second as the index cannot be trusted
# from the stat cache, so git rehashes it. A copy of the index that took a later
# mtime would trust it, and name a blob the tests never saw. The times are fixed
# rather than raced, and ctime is left out of the comparison, so the case is the
# same on every run: the staged and the rewritten file share size and mtime.
new_repo; with_gate
git config core.trustctime false
printf '.harness/\n' > .gitignore
mkdir -p src && echo 'aaa' > src/a.ts
git add . && git commit -qm base
git switch -qc racy
echo 'bbb' > src/a.ts && touch -t 202601011000 src/a.ts
git add src/a.ts
echo 'ccc' > src/a.ts && touch -t 202601011000 src/a.ts
touch -t 202601011000 .git/index
gate unit
assert_eq "a file rewritten at the same size and second as the index verifies" "$RC" 0
assert_eq "and the stamp holds what the tests saw, not the stale stat cache" \
  "$(git cat-file -p "$(stamp_field tree):src/a.ts")" "ccc"
mkdir -p .githooks && cp "$HOME_DIR/core/pre-commit" .githooks/pre-commit
chmod +x .githooks/pre-commit
git config core.hooksPath .githooks
set +e; OUT=$(git commit -qm staged-version 2>&1); RC=$?; set -e
assert_eq "so committing the staged version nobody tested is refused" "$RC" 1
assert_has "naming it" "$OUT" "src/a.ts"
done_repo

new_repo; with_gate
printf '.harness/\n' > .gitignore
with_ignored_submodule
git -C m checkout -q main
gate unit
assert_eq "a submodule moved under ignore=all verifies" "$RC" 0
assert_eq "and the stamp names the commit checked out in it" \
  "$(git rev-parse "$(stamp_field tree):m")" "$(git -C m rev-parse HEAD)"
assert_no "not the one the index still has" "$(git rev-parse "$(stamp_field tree):m")" "$(git rev-parse HEAD:m)"
rm -rf "$SM"
done_repo

# A repository with no commit cannot be named in a tree. Refused, with the way
# out: 0.28.0 never looked, so this is the one tree it verified that 0.29.0 will not.
new_repo; with_gate
printf '.harness/\n' > .gitignore
mkdir -p vendor/x && git -C vendor/x init -q
gate unit
assert_eq "a nested repository with no commit is an identity failure" "$RC" 2
assert_has "naming it" "$OUT" "vendor/x"
assert_has "saying why" "$OUT" "a git repository with no commit"
assert_has "and what to do" "$OUT" "Ignore it (.gitignore) or commit in it"
assert_nofile "with no stamp" .harness/stamp
printf 'vendor/x/\n' >> .gitignore
gate unit
assert_eq "ignored, it verifies" "$RC" 0
sed '/vendor/d' .gitignore > .gitignore.new && mv .gitignore.new .gitignore
echo x > vendor/x/f
git -C vendor/x add f
git -C vendor/x -c user.email=t@example.com -c user.name=Test -c commit.gpgsign=false commit -qm one
gate unit
assert_eq "and with a commit in it, it verifies too" "$RC" 0
done_repo

fi # want stamp
if want lifecycle; then
# ------------------------------------------- the stamp's lifecycle (P1, C4) ----
# A config whose `slow` target holds the run inside its tests until it is told
# to go, so a test can act while a verification is in progress. The signals
# live outside the repository: a file written there would change the tree.
slow_config() {
  SIG=$(mktemp -d); export SIG
  cat > scripts/harness/config.sh <<'CFG'
HARNESS_CODE_PATHS="src spec"
harness_gates() { echo "STUB gates"; }
harness_test_selected() {
  case $1 in
    slow)
      : > "$SIG/started.$$"
      n=0
      while [ ! -f "$SIG/go" ] && [ "$n" -lt 100 ]; do sleep 0.1; n=$((n + 1)); done ;;
    bad) return 1 ;;
  esac
  echo "STUB selected: $*"
}
harness_test_all() { echo "STUB all"; }
CFG
}

echo ""
echo "the stamp's lifecycle"

new_repo; with_gate; slow_config
gate good
assert_file "a passing run stamps" .harness/stamp
gate bad
assert_eq "a failing run after it fails" "$RC" 1
assert_nofile "and leaves no stamp - not even the older one" .harness/stamp
rm -rf "$SIG"
done_repo

new_repo; with_gate
gate unit
BEFORE=$(cat .harness/stamp)
gate
assert_eq "a run refused for its arguments" "$RC" 2
assert_eq "leaves the existing stamp untouched" "$(cat .harness/stamp)" "$BEFORE"
mkdir -p src && echo 'x' > src/code.ts
gate --docs-only
assert_eq "so does a --docs-only refused for code" "$RC" 2
assert_eq "byte for byte" "$(cat .harness/stamp)" "$BEFORE"
gate --floor
assert_eq "--floor leaves it in place as well" "$(cat .harness/stamp)" "$BEFORE"
done_repo

# Interrupted while its tests run: the stamp was removed when it started, and
# nothing replaces it.
new_repo; with_gate; slow_config
gate unit
sh scripts/harness/verify slow >/dev/null 2>&1 &
PID=$!
wait_for "$SIG/started.$PID"
kill -TERM "$PID"
: > "$SIG/go"
set +e; wait "$PID"; RC=$?; set -e
assert_eq "a run killed during its tests fails" "$([ "$RC" -ne 0 ] && echo failed)" "failed"
assert_nofile "and leaves no stamp" .harness/stamp
assert_eq "no draft" "$(ls .harness | grep -c 'stamp.draft' || :)" "0"
assert_nofile "and releases the lock it took" .harness/verify.lock
rm -rf "$SIG"
done_repo

# Interrupted while the identity is being computed: the temporary index is the
# trap's to remove.
new_repo; with_gate
SIG=$(mktemp -d); export SIG
fake_git 'case " $* " in *" add -A "*)
  : > "$SIG/in-add"
  n=0; while [ ! -f "$SIG/go" ] && [ "$n" -lt 100 ]; do sleep 0.1; n=$((n + 1)); done ;;
esac'
PATH="$R/.git/fakebin:$PATH" sh scripts/harness/verify unit >/dev/null 2>&1 &
PID=$!
wait_for "$SIG/in-add"
assert_eq "while the identity is computed there is a temporary index" \
  "$(ls .git | grep -c '^norma-index\.' || :)" "1"
kill -TERM "$PID"
: > "$SIG/go"
set +e; wait "$PID"; set -e
assert_eq "an interrupted run leaves no temporary index" "$(ls .git | grep -c '^norma-index\.' || :)" "0"
assert_nofile "and no stamp" .harness/stamp
rm -rf "$SIG"
done_repo

new_repo; with_gate
mkdir -p .harness
sh -c 'exit 0' &
DEAD=$!
wait "$DEAD"
: > ".harness/stamp.draft.$DEAD.abcdef"
: > ".git/norma-index.$DEAD.abcdef"
: > ".harness/stamp.draft.$$.ghijkl"
# pid 1 is alive and not ours: kill -0 fails with "not permitted", not "no such
# process", and the file must survive that too.
: > ".harness/stamp.draft.1.mnopqr"
gate unit
assert_nofile "a draft left by a dead run is cleaned by the next one" ".harness/stamp.draft.$DEAD.abcdef"
assert_nofile "so is its temporary index" ".git/norma-index.$DEAD.abcdef"
assert_file "a draft of a live process is left alone" ".harness/stamp.draft.$$.ghijkl"
assert_file "nor one whose process kill -0 is not permitted to signal" ".harness/stamp.draft.1.mnopqr"
done_repo

new_repo; with_gate; with_run; slow_config
printf '.harness/\n' > .gitignore
git switch -qc p1-demo
sh scripts/harness/run start p1-demo >/dev/null
sh scripts/harness/verify slow >/dev/null 2>&1 &
P1=$!
wait_for "$SIG/started.$P1"
# One gate run per worktree (#59): the second is refused instead of racing the
# first on the same stamp, and the refusal says who holds the lock and where.
gate slow
assert_eq "a second run in the same worktree is refused" "$RC" 2
assert_has "naming the holder's pid" "$OUT" "held by pid $P1"
assert_has "and the lock's path" "$OUT" ".harness/verify.lock"
assert_eq "leaving the holder's lock intact" "$(cat .harness/verify.lock/pid 2>/dev/null)" "$P1"
assert_nofile "and starting nothing, so no stamp is removed" .harness/stamp
: > "$SIG/go"
set +e; wait "$P1"; RC1=$?; set -e
assert_eq "the run that held the lock passes" "$RC1" 0
assert_eq "leaving one stamp, naming that tree" "$(stamp_field tree)" "$(git add -A && git write-tree)"
assert_eq "and one event, because the other never started" \
  "$(grep -c '"outcome": "pass"' .harness/run-events.jsonl)" "1"
assert_nofile "and the lock released with it" .harness/verify.lock
rm -rf "$SIG"
done_repo

# A lock left by a run that was killed outright is recovered, on the rule the
# sweep uses: `kill -0` answering "No such process", and nothing else.
new_repo; with_gate
mkdir -p .harness/verify.lock
sh -c 'exit 0' &
DEAD=$!
wait "$DEAD"
printf '%s\n' "$DEAD" > .harness/verify.lock/pid
gate unit
assert_eq "a lock whose holder is gone is recovered" "$RC" 0
assert_file "and the run stamps" .harness/stamp
assert_nofile "taking the lock with it" .harness/verify.lock
done_repo

# Any other holder is never displaced: a live pid, or a lock with no pid to read.
new_repo; with_gate
mkdir -p .harness/verify.lock
# pid 1 is alive and not ours: kill -0 fails with "not permitted", not "no such
# process", so it must be left alone.
printf '1\n' > .harness/verify.lock/pid
gate unit
assert_eq "a lock held by a live pid is never taken" "$RC" 2
assert_has "the refusal names the pid" "$OUT" "held by pid 1"
assert_has "and the path a human can remove" "$OUT" "/.harness/verify.lock is held by pid 1"
assert_file "leaving the lock where it is" .harness/verify.lock
rm -f .harness/verify.lock/pid
gate unit
assert_eq "nor is a lock with no pid to read" "$RC" 2
assert_has "saying so" "$OUT" "holds no pid"
assert_file "and naming the path" .harness/verify.lock
done_repo

# Two worktrees keep their runtime state apart, so they never wait on each other.
new_repo; with_gate; slow_config
printf '.harness/\n' > .gitignore
git add -A && git -c core.hooksPath=/dev/null commit -qm worktree-base
WT=$(mktemp -d)/wt
git worktree add -q "$WT" -b other HEAD
sh scripts/harness/verify slow >/dev/null 2>&1 &
P1=$!
wait_for "$SIG/started.$P1"
( cd "$WT" && sh scripts/harness/verify slow >/dev/null 2>&1 ) &
P2=$!
wait_for "$SIG/started.$P2"
assert_file "each worktree has its own lock" "$WT/.harness/verify.lock"
: > "$SIG/go"
set +e; wait "$P1"; RC1=$?; wait "$P2"; RC2=$?; set -e
assert_eq "two worktrees verify at the same time, neither waiting" "$RC1$RC2" "00"
assert_file "each keeps its own stamp" "$WT/.harness/stamp"
assert_file "and the first keeps its own" .harness/stamp
rm -rf "$(dirname "$WT")" "$SIG"
done_repo

# The tree changes under a slow run. A second run cannot start to verify the new
# tree - the lock says so - and the first one fails on the tree it did not test.
new_repo; with_gate; slow_config
printf '.harness/\n' > .gitignore
mkdir -p src && echo 'one' > src/a.ts
sh scripts/harness/verify slow >/dev/null 2>&1 &
PID=$!
wait_for "$SIG/started.$PID"
echo 'two' > src/a.ts
gate fast
assert_eq "a run that would verify the new tree cannot start while the old one runs" "$RC" 2
assert_has "because the first run holds the lock" "$OUT" "another verification is still running"
: > "$SIG/go"
set +e; wait "$PID"; RC=$?; set -e
assert_eq "the slow run, whose tree changed under it, fails" "$RC" 1
assert_nofile "and leaves no stamp" .harness/stamp
assert_nofile "and releases its lock" .harness/verify.lock
rm -rf "$SIG"
done_repo

# The authority is recomputed at the end: a policy that moved while the tests ran
# is not the one they were chosen under, whatever the tree says.
new_repo; with_gate; with_run
printf '.harness/\n' > .gitignore
cat > scripts/harness/config.sh <<'CFG'
HARNESS_CODE_PATHS="src spec"
harness_gates() { git commit -q --allow-empty -m moved; }
harness_test_selected() { echo "STUB selected: $*"; }
harness_test_all() { echo "STUB all"; }
CFG
git add -A && git -c core.hooksPath=/dev/null commit -qm harness
# On the default branch the authority is HEAD, so a commit there moves it - which
# is what a checkout with no remote looks like.
sh scripts/harness/run start authority-demo >/dev/null
gate unit
assert_eq "a gate that moves the authority fails the run" "$RC" 1
assert_has "recorded as authority_changed" \
  "$(tail -n 1 .harness/run-events.jsonl)" '"reason": "authority_changed"'
assert_nofile "and publishes nothing" .harness/stamp
done_repo

# The task run is read once, at the start: a run closed and started in between is
# a different task, and this evidence is not its.
new_repo; with_gate; with_run; slow_config
printf '.harness/\n' > .gitignore
git switch -qc p1-demo
sh scripts/harness/run start p1-demo >/dev/null
sh scripts/harness/verify slow >/dev/null 2>&1 &
PID=$!
wait_for "$SIG/started.$PID"
sh scripts/harness/run close >/dev/null
sh scripts/harness/run start p1-demo >/dev/null
: > "$SIG/go"
set +e; wait "$PID"; RC=$?; set -e
assert_eq "a task run closed and started during a verification fails it" "$RC" 1
assert_has "recorded as run_changed" \
  "$(tail -n 1 .harness/run-events.jsonl)" '"reason": "run_changed"'
assert_nofile "and publishes nothing" .harness/stamp
rm -rf "$SIG"
done_repo

fi # want lifecycle
if want contract; then
# ------------------------------------------------------- the gate contract ----
echo ""
echo "the config.sh contract"

new_repo
mkdir -p scripts/harness
cp "$HOME_DIR/core/verify" scripts/harness/verify
gate --docs-only
assert_eq "no config.sh is a hard failure" "$RC" 2
assert_has "and it says how to fix it" "$OUT" "norma install"
done_repo

new_repo; with_gate
grep -v '^harness_gates' scripts/harness/config.sh > c && mv c scripts/harness/config.sh
gate_committed
gate --docs-only
assert_eq "a config without harness_gates is a hard failure" "$RC" 2
assert_has "naming what is missing" "$OUT" "harness_gates"
done_repo

new_repo; with_gate
grep -v '^HARNESS_CODE_PATHS' scripts/harness/config.sh > c && mv c scripts/harness/config.sh
gate --docs-only
assert_eq "a config without HARNESS_CODE_PATHS is a hard failure" "$RC" 2
done_repo

fi # want contract
if want run; then
# --------------------------------------------------------- the run context ----
echo ""
echo "the run context"

new_repo; with_run
ctx status
assert_eq "status without a context is not a failure" "$RC" 0
assert_has "and says so plainly" "$OUT" "normal state"
ctx event verify outcome=pass
assert_eq "an event without a context is a silent no-op" "$RC" 0
assert_nofile "writing nothing at all" "$R/.harness/run-events.jsonl"
done_repo

new_repo; with_run
git switch -qc phase-16-demo
ctx start phase-16-demo
assert_eq "start creates a run" "$RC" 0
assert_file "as a file in the worktree, not an environment variable" "$R/.harness/run.json"
assert_has "printing the identity it minted" "$OUT" "nr_"
first=$(sed -n 's/^  "run_id": "\(.*\)",$/\1/p' .harness/run.json)
ctx start phase-16-demo
assert_eq "starting again on the same branch reuses it" "$RC" 0
assert_eq "rather than minting a second identity for one task" \
  "$(sed -n 's/^  "run_id": "\(.*\)",$/\1/p' .harness/run.json)" "$first"
done_repo

new_repo; with_run
git switch -qc branch-a
sh scripts/harness/run start task-a >/dev/null
git switch -qc branch-b
ctx start task-b
assert_eq "an active run from another branch refuses the new one" "$RC" 2
assert_has "naming the branch it belongs to" "$OUT" "branch-a"
assert_has "and how to end it" "$OUT" "run close"
done_repo

new_repo; with_run
git switch -qc branch-a
sh scripts/harness/run start task-a >/dev/null
git switch -qc branch-b
sh scripts/harness/run event verify outcome=pass
assert_has "an event collected against a drifted context is marked stale" \
  "$(cat .harness/run-events.jsonl)" '"stale": true'
done_repo

new_repo; with_run
git switch -qc phase-16-demo
sh scripts/harness/run start phase-16-demo >/dev/null
ctx start 'not a slug'
assert_eq "a slug with a space is refused" "$RC" 2
ctx start ok --kind sideways
assert_eq "a kind outside the two is refused" "$RC" 2
assert_has "naming both of them" "$OUT" "benchmark"
ctx event verify Mode=full
assert_eq "an event key that is not lowercase is refused" "$RC" 2
ctx event Verify mode=full
assert_eq "an event type that is not lowercase is refused" "$RC" 2
ctx event verify lonely
assert_eq "an event field that is not key=value is refused" "$RC" 2
done_repo

new_repo; with_run
git switch -qc phase-16-demo
sh scripts/harness/run start phase-16-demo >/dev/null
sh scripts/harness/run event review 'verdict=he said "no"' blocking=2
assert_has "a quote in a value is escaped rather than breaking the line" \
  "$(cat .harness/run-events.jsonl)" '\"no\"'
assert_has "an integer stays an integer" "$(cat .harness/run-events.jsonl)" '"blocking": 2'
assert_eq "one event is one line" "$(wc -l < .harness/run-events.jsonl | tr -d ' ')" "1"
# Digits and dashes are not an integer, and reading them as one emitted a bare
# 2026-09-16 into the log: not JSON at all, in the one field the whole
# correlation hangs on.
sh scripts/harness/run event agent_session runtime=codex session_id=2026-09-16 turns=-3
assert_has "an id of digits and dashes is quoted, not emitted as a number" \
  "$(tail -1 .harness/run-events.jsonl)" '"session_id": "2026-09-16"'
assert_has "while a negative integer is still a number" \
  "$(tail -1 .harness/run-events.jsonl)" '"turns": -3'
assert_has "and a lone dash is a string" \
  "$(sh scripts/harness/run event review verdict=- && tail -1 .harness/run-events.jsonl)" '"verdict": "-"'
done_repo

# git allows a double quote in a branch name, and the branch reaches both the
# context and every event written against it.
new_repo; with_run
git switch -qc 'quote"branch'
ctx start awkward-branch
assert_eq "a branch name carrying a quote does not break the context" "$RC" 0
assert_has "it is escaped where it is stored" "$(cat .harness/run.json)" 'quote\"branch'
sh scripts/harness/run event verify outcome=pass
assert_no "and the event it stamps is not marked stale by its own branch" \
  "$(cat .harness/run-events.jsonl)" '"stale": true'
done_repo

new_repo; with_run
ctx
assert_eq "no subcommand prints the usage" "$RC" 2
assert_has "naming start" "$OUT" "run start"
assert_has "and close" "$OUT" "run close"
assert_has "starting at the first command, with no blank line from the comment block" \
  "$(printf '%s' "$OUT" | head -1)" "run start"
done_repo

new_repo; with_run
git switch -qc phase-16-demo
sh scripts/harness/run start phase-16-demo >/dev/null
sh scripts/harness/run event agent_session runtime=claude-code session_id=abc turns=7
ctx close reports/norma-run.json
assert_eq "close writes the durable summary" "$RC" 0
assert_file "at the path it was given, creating the directory" "$R/reports/norma-run.json"
assert_has "carrying the run" "$(cat reports/norma-run.json)" "norma.run.summary/1"
assert_has "and the session that has to be correlated with it" \
  "$(cat reports/norma-run.json)" "claude-code"
assert_nofile "and removes the context, so no task inherits another's run" "$R/.harness/run.json"
assert_nofile "including its events" "$R/.harness/run-events.jsonl"
ctx close
assert_eq "closing nothing is not a failure" "$RC" 0
done_repo

new_repo; with_run
git switch -qc phase-16-demo
sh scripts/harness/run start phase-16-demo >/dev/null
ctx close
assert_eq "a run with no events still closes" "$RC" 0
assert_has "with an empty event list rather than a broken one" "$OUT" '"events": []'
done_repo

# close names the review rounds nobody recorded, on stderr and as a notice only:
# close_rounds <round>... records one review event per round and closes.
close_rounds() {
  new_repo; with_run
  git switch -qc rounds
  sh scripts/harness/run start rounds >/dev/null
  sh scripts/harness/run event verify outcome=pass round=9
  sh scripts/harness/run event review verdict=pass
  for r in "$@"; do sh scripts/harness/run event review review=adversarial "round=$r" blocking=0; done
  cp .harness/run-events.jsonl "$R/events"
  sh scripts/harness/run close out.json >"$R/stdout" 2>"$R/stderr"; RC=$?
  ERR=$(cat "$R/stderr")
}

close_rounds
assert_eq "no review with a round leaves close silent" "$RC:$ERR" "0:"
done_repo
close_rounds 3 1 2 3
assert_eq "repeated and unordered rounds with no gap leave it silent" "$RC:$ERR" "0:"
done_repo

close_rounds 7 2 5 2
assert_eq "a missing round does not change the exit code" "$RC" 0
assert_has "close names every round missing below the last" "$ERR" "no review event recorded as round 1, 3-4, 6 of 7"
assert_has "says there is nothing to repeat or reopen" "$ERR" "do not repeat a review or a verification, and do not reopen the run"
assert_has "that the pull request is where to say it" "$ERR" "mention it in the pull request"
assert_has "and that a run closed earlier may hold them" "$ERR" "closed earlier on this branch, they may be in its summary"
assert_eq "the notice stays off stdout" "$(wc -l < "$R/stdout" | tr -d ' ')" 1
assert_eq "the summary holds the recorded events and no other" \
  "$(sed -n '/"norma.event/{s/^    //;s/,$//;p;}' out.json)" "$(cat "$R/events")"
assert_nofile "and the run is closed" "$R/.harness/run.json"
done_repo

for r in "1 files_in_change=12 verdict=not_safe" 0 -2 1000 ""; do
  close_rounds "$r"
  assert_eq "an unreadable round does not fail close: '$r'" "$RC" 0
  assert_has "it is quoted as unreadable: '$r'" "$ERR" "unreadable round in a review event: '$r'"
  assert_no "and names no round as missing: '$r'" "$ERR" "no review event"
  done_repo
done
close_rounds "1 files_in_change=12" 2
assert_has "an unreadable round is not taken for the one it starts with" "$ERR" "no review event recorded as round 1 of 2"
done_repo

# The review brief: only what nobody implementing the change wrote, each piece
# asked of what owns it - the run, the gate's --files and --explain, the stamp, and
# land's minimum tier - and what cannot be had said rather than left out.
brief_repo() {
  new_repo; with_gate; with_run
  cp "$HOME_DIR/core/land" scripts/harness/land && chmod +x scripts/harness/land
  printf '.harness/\n' > .gitignore
  echo 'harness_select() { echo spec/a.test.ts; }' >> scripts/harness/config.sh
  echo 'review rules' > REVIEW.md
  mkdir -p docs/harness && echo steps > docs/harness/mandatory-steps.md
  git add REVIEW.md docs
  gate_committed
  git update-ref refs/remotes/origin/master HEAD
  git symbolic-ref refs/remotes/origin/HEAD refs/remotes/origin/master
  git switch -qc feature
}
BRIEF=.harness/review-brief.md

brief_repo
sh scripts/harness/run start pay-fix >/dev/null
mkdir -p openspec/changes/pay-fix src spec
echo want > openspec/changes/pay-fix/proposal.md
echo 'export const a = 1;' > src/a.ts
echo 'expect(a).toBe(1)' > spec/a.test.ts
gate --changed
ctx brief
assert_eq "brief writes the review brief" "$RC" 0
assert_file "into .harness/review-brief.md" "$R/$BRIEF"
B=$(cat "$BRIEF")
assert_has "it names the run it started from" "$B" "change \`pay-fix\`, branch \`feature\`"
assert_has "and the requirement the run's change has" "$B" "requirement: \`openspec/changes/pay-fix/proposal.md\`"
assert_has "the diff against the authority" "$B" "Against $(git rev-parse --short=7 master), the authority commit"
assert_has "its stat" "$B" "src/a.ts"
assert_has "every file the change set holds" "$B" "\`A src/a.ts\`"
assert_has "a test file flagged as one" "$B" "\`A spec/a.test.ts\` (test)"
assert_no "and code not" "$B" "\`A src/a.ts\` (test)"
assert_has "the focus a test change calls for" "$B" "test changes must not drop guarantees"
assert_has "the gate's own explanation" "$B" "harness: selection: spec/a.test.ts"
assert_has "with its profile" "$B" "harness: profile: scoped"
assert_has "the verification on record, with its profile" "$B" "mode \`changed\`, profile \`scoped\`"
assert_has "and its targets" "$B" "- target: \`spec/a.test.ts\`"
assert_has "the stamp's tree against the HEAD tree" "$B" "the stamp's tree is NOT the HEAD tree"
assert_no "a stamp on the authority base needs no re-verification" "$B" "must be re-verified"
assert_has "the minimum tier, from land" "$B" "**standard**, from \`scripts/harness/land --tier\`"
assert_has "with land's reasons" "$B" "land: standard: it touches spec/a.test.ts, which needs tests"
assert_has "and the rule that a reviewer only raises it" "$B" "can raise the tier and require more verification, never lower it"
assert_has "it points at REVIEW.md" "$B" "- \`REVIEW.md\`"
assert_has "and at docs/harness" "$B" "- \`docs/harness/mandatory-steps.md\`"
git add -A && git -c core.hooksPath=/dev/null commit -qm change
gate --changed
ctx brief
assert_has "a stamp of the committed tree is said to be one" "$(cat "$BRIEF")" "the stamp's tree is the HEAD tree"
done_repo

# A stamp made against another base was judged by another policy, and by a default
# branch that has moved: the brief says so, from the authority the gate reports in
# its against line - never one it works out itself.
brief_repo
OLD_BASE=$(git rev-parse master)
mkdir -p src && echo 'export const a = 1;' > src/a.ts
gate unit
git add -A && git -c core.hooksPath=/dev/null commit -qm change
git switch -q master
echo more > more.txt && git add more.txt && git -c core.hooksPath=/dev/null commit -qm more
# The default branch as a fetch would leave it: the gate reads origin/HEAD's tip.
git update-ref refs/remotes/origin/master HEAD
NEW7=$(git rev-parse master | cut -c1-7)
git switch -q feature
git -c core.hooksPath=/dev/null merge -q --no-edit master
ctx brief
B=$(cat "$BRIEF")
assert_has "the authority is the one the gate reports" "$B" "Against $NEW7, the authority commit"
assert_has "a stamp verified against another base says which" "$B" "the stamp was verified against base \`$OLD_BASE\`"
assert_has "and against which authority it must be re-verified" "$B" "and the authority is \`$NEW7\`: it must be re-verified on the current base"
done_repo

brief_repo
echo notes > notes.md
ctx brief
B=$(cat "$BRIEF")
assert_has "with no run, it says nothing records what the change started from" "$B" "no run context"
assert_has "with no stamp, it says so" "$B" "NO STAMP in .harness/stamp"
assert_has "a docs-only change is profile checks" "$B" "harness: profile: checks"
assert_has "and a quick review" "$B" "**quick**"
assert_no "with no test focus" "$B" "test changes must not drop guarantees"
assert_has "documentation gets its own" "$B" "documentation changed"
done_repo

# No authority: --explain and --files cannot answer, and the brief says so.
brief_repo
git checkout -q --orphan stray
git -c core.hooksPath=/dev/null commit -qm stray
ctx brief
assert_eq "a brief with nothing to explain is still written" "$RC" 0
B=$(cat "$BRIEF")
assert_has "saying --explain failed" "$B" "\`scripts/harness/verify --explain\` FAILED (exit 2)"
assert_has "with the gate's own reason" "$B" "no authority commit"
assert_has "and that the change set could not be read" "$B" "The change set could not be read"
assert_has "and the tier as deep" "$B" "**deep**"
done_repo

fi # want run
if want records; then
# ------------------------------------------ the gate records what it decided ----
echo ""
echo "the gate and the run context"

new_repo; with_gate
gate unit
assert_eq "the gate passes with no run context at all" "$RC" 0
assert_file "and still writes its stamp" "$R/.harness/stamp"
done_repo

new_repo; with_gate; with_run; gate_committed
git switch -qc phase-16-demo
sh scripts/harness/run start phase-16-demo >/dev/null
gate unit
assert_eq "the gate passes with a run context" "$RC" 0
assert_has "recording the mode" "$(cat .harness/run-events.jsonl)" '"mode": "selected"'
assert_has "and the selection a reviewer has to judge" \
  "$(cat .harness/run-events.jsonl)" '"selection": "unit"'
assert_has "and that it passed" "$(cat .harness/run-events.jsonl)" '"outcome": "pass"'
gate --full
assert_has "--full is recorded as what it is" "$(cat .harness/run-events.jsonl)" '"mode": "full"'
gate --docs-only
assert_has "so is --docs-only" "$(cat .harness/run-events.jsonl)" '"mode": "docs-only"'
done_repo

new_repo; with_gate; with_run
git switch -qc phase-16-demo
sh scripts/harness/run start phase-16-demo >/dev/null
gate
assert_eq "a gate refused for naming no target still exits 2" "$RC" 2
assert_eq "and records nothing: nothing was verified" \
  "$(wc -l < .harness/run-events.jsonl | tr -d ' ')" "0"
done_repo

new_repo; with_gate; with_run
git switch -qc phase-16-demo
cat > scripts/harness/config.sh <<'STUB'
HARNESS_CODE_PATHS="src"
harness_gates() { echo gates; }
harness_test_selected() { return 3; }
harness_test_all() { return 0; }
STUB
sh scripts/harness/run start phase-16-demo >/dev/null
gate unit
assert_eq "a failing suite still fails the gate with its own code" "$RC" 3
assert_has "and the failure is recorded as a failure" \
  "$(cat .harness/run-events.jsonl)" '"outcome": "fail"'
assert_has "with the code that caused it" "$(cat .harness/run-events.jsonl)" '"exit_code": 3'
assert_nofile "and no stamp is written" "$R/.harness/stamp"
done_repo

new_repo; with_gate; with_run
git switch -qc phase-16-demo
sh scripts/harness/run start phase-16-demo >/dev/null
printf '#!/bin/sh\nexit 9\n' > scripts/harness/run
gate unit
assert_eq "a broken 'run' costs a record, never a verification" "$RC" 0
assert_file "the stamp is written regardless" "$R/.harness/stamp"
done_repo

fi # want records
if want clock; then
# ------------------------------------------------- the gate's own clock -------
echo ""
echo "how long a verification took"

# A PATH entry that forces the gate onto one clock source, so these tests do not
# depend on what the machine running them happens to have. Each stub answers the
# probe the gate makes, and nothing else.
stub_clock() {
  mkdir -p "$R/stubbin"
  # The stub keeps its count in the checkout; out of the tree under test, or the
  # count it writes mid-run would be a tree that changed while it was verified.
  printf 'stubbin/\n' >> .git/info/exclude
  TICKS="$R/stubbin/ticks"; export TICKS
  # Three reads per gate run, not two: the probe that picks the source spends
  # one before the interval even starts. The first two answer the same value so
  # the measured interval is the third minus the second.
  cat > "$R/stubbin/tick" <<'TICK'
#!/bin/sh
n=0
[ -f "$TICKS" ] && n=$(cat "$TICKS")
n=$((n + 1))
echo "$n" > "$TICKS"
echo "$n"
TICK
  chmod +x "$R/stubbin/tick"
  # A BSD date with no %N prints the letter, which is why the probe reads the
  # answer for digits instead of checking the platform. Every source below perl
  # needs this, because `date` is now tried first.
  cat > "$R/stubbin/no_ns_date" <<'DATE'
#!/bin/sh
case ${1:-} in
  +%s%N) echo 1700000000N ;;
  *) exec /bin/date "$@" ;;
esac
DATE
  case $1 in
    realtime_ns)
      # perl leaves a mark if it is ever run. It must not be: `date` answered.
      cat > "$R/stubbin/perl" <<'PERL'
#!/bin/sh
touch "$(dirname "$0")/perl-was-run"
exit 1
PERL
      chmod +x "$R/stubbin/perl"
      cat > "$R/stubbin/date" <<'DATE'
#!/bin/sh
case ${1:-} in
  +%s%N)
    case $(sh "$(dirname "$0")/tick") in
      1|2) echo 1700000000000000000 ;;
      *) echo 1700000000347000000 ;;
    esac
    ;;
  *) exec /bin/date "$@" ;;
esac
DATE
      chmod +x "$R/stubbin/date"
      ;;
    monotonic)
      cp "$R/stubbin/no_ns_date" "$R/stubbin/date"; chmod +x "$R/stubbin/date"
      # 1000 ms, then 1347 ms: 347 ms elapsed, and it cannot go backwards.
      cat > "$R/stubbin/perl" <<'PERL'
#!/bin/sh
case $(sh "$(dirname "$0")/tick") in
  1|2) echo 1000 ;;
  *) echo 1347 ;;
esac
PERL
      chmod +x "$R/stubbin/perl"
      ;;
    realtime_s)
      cp "$R/stubbin/no_ns_date" "$R/stubbin/date"; chmod +x "$R/stubbin/date"
      printf '#!/bin/sh\nexit 1\n' > "$R/stubbin/perl"
      chmod +x "$R/stubbin/perl"
      ;;
    perl_dies)
      cp "$R/stubbin/no_ns_date" "$R/stubbin/date"; chmod +x "$R/stubbin/date"
      # Answers the probe, then fails. `clock_ms` runs inside `record_from`,
      # where `set -e` is armed, so before this was guarded a clock that broke
      # between the probe and the first read killed the whole verification.
      cat > "$R/stubbin/perl" <<'PERL'
#!/bin/sh
case $(sh "$(dirname "$0")/tick") in
  1) echo 1000 ;;
  *) exit 1 ;;
esac
PERL
      chmod +x "$R/stubbin/perl"
      ;;
    busybox)
      printf '#!/bin/sh\nexit 1\n' > "$R/stubbin/perl"
      chmod +x "$R/stubbin/perl"
      # BusyBox does not implement %N and drops it without complaining: the
      # answer is bare epoch seconds, all digits, exit 0. Verified in alpine.
      # Trimming six characters off that yields 1789, which the gate would
      # publish as milliseconds while a two-second run measured zero.
      cat > "$R/stubbin/date" <<'DATE'
#!/bin/sh
case ${1:-} in
  +%s%N|+%s) echo 1789726082 ;;
  *) exec /bin/date "$@" ;;
esac
DATE
      chmod +x "$R/stubbin/date"
      ;;
    date_dies)
      printf '#!/bin/sh\nexit 1\n' > "$R/stubbin/perl"
      chmod +x "$R/stubbin/perl"
      # Answers the probe, then fails outright. `clock_ms` runs inside
      # `record_from` before any `set +e`, so a bare `ns=$(date ...)` hands
      # date's status to a live `set -e` and ends the verification.
      cat > "$R/stubbin/date" <<'DATE'
#!/bin/sh
case ${1:-} in
  +%s%N)
    case $(sh "$(dirname "$0")/tick") in
      1) echo 1700000000000000000 ;;
      *) exit 1 ;;
    esac
    ;;
  *) exec /bin/date "$@" ;;
esac
DATE
      chmod +x "$R/stubbin/date"
      ;;
    backwards)
      printf '#!/bin/sh\nexit 1\n' > "$R/stubbin/perl"
      chmod +x "$R/stubbin/perl"
      # The wall clock steps back between the two reads, which is what NTP does.
      cat > "$R/stubbin/date" <<'DATE'
#!/bin/sh
case ${1:-} in
  +%s%N)
    case $(sh "$(dirname "$0")/tick") in
      1|2) echo 1700000005000000000 ;;
      *) echo 1700000000000000000 ;;
    esac
    ;;
  *) exec /bin/date "$@" ;;
esac
DATE
      chmod +x "$R/stubbin/date"
      ;;
    near_epoch)
      printf '#!/bin/sh\nexit 1\n' > "$R/stubbin/perl"
      chmod +x "$R/stubbin/perl"
      # A clock inside the first second of 1970 - no RTC battery, no NTP yet -
      # makes `date +%s%N` start with a zero, and `$(( 0985000000 / 1000000 ))`
      # is a fatal "value too great for base", not a non-zero status.
      cat > "$R/stubbin/date" <<'DATE'
#!/bin/sh
case ${1:-} in
  +%s%N)
    case $(sh "$(dirname "$0")/tick") in
      1|2) echo 0985000000 ;;
      *) echo 1332000000 ;;
    esac
    ;;
  # The seconds have to agree with the nanoseconds: the gate measures one
  # against the other to catch a %N that was never expanded.
  +%s) echo 0 ;;
  *) exec /bin/date "$@" ;;
esac
DATE
      chmod +x "$R/stubbin/date"
      ;;
  esac
}

# the gate, on a stubbed clock
staged_gate() {
  set +e
  OUT=$(PATH="$R/stubbin:$PATH" sh scripts/harness/verify "$@" 2>&1)
  RC=$?
  set -e
}

new_repo; with_gate; with_run
git switch -qc clock-demo
sh scripts/harness/run start clock-demo >/dev/null
gate unit
EVENT=$(cat .harness/run-events.jsonl)
assert_has "the record says which clock measured it" "$EVENT" '"duration_clock"'
assert_eq "and it is one of the three the gate knows" \
  "$(printf '%s' "$EVENT" | sed -n 's/.*"duration_clock": "\([a-z_]*\)".*/\1/p' \
     | grep -cE '^(monotonic|realtime_ns|realtime_s)$')" "1"
done_repo

new_repo; with_gate; with_run
git switch -qc clock-demo
stub_clock realtime_ns
sh scripts/harness/run start clock-demo >/dev/null
staged_gate unit
assert_eq "a date that does nanoseconds is what the gate reaches for first" \
  "$(sed -n 's/.*"duration_clock": "\([a-z_]*\)".*/\1/p' .harness/run-events.jsonl)" "realtime_ns"
assert_has "and a verification under a second leaves a usable measurement" \
  "$(cat .harness/run-events.jsonl)" '"duration_ms": 347'
assert_has "with the legacy field truncated to whole seconds, as it always was" \
  "$(cat .harness/run-events.jsonl)" '"duration_s": 0'
assert_no "and no quotes around either: they are numbers, not strings" \
  "$(cat .harness/run-events.jsonl)" '"duration_ms": "'
assert_nofile "and perl is never spawned, which is the point of that order" \
  "$R/stubbin/perl-was-run"
done_repo

new_repo; with_gate; with_run
git switch -qc clock-demo
stub_clock monotonic
sh scripts/harness/run start clock-demo >/dev/null
staged_gate unit
assert_eq "a date without %N is what sends the gate to the monotonic clock" \
  "$(sed -n 's/.*"duration_clock": "\([a-z_]*\)".*/\1/p' .harness/run-events.jsonl)" "monotonic"
assert_has "which measures the same sub-second run" \
  "$(cat .harness/run-events.jsonl)" '"duration_ms": 347'
done_repo

new_repo; with_gate; with_run
git switch -qc clock-demo
stub_clock realtime_s
sh scripts/harness/run start clock-demo >/dev/null
staged_gate unit
assert_eq "with neither, only whole seconds are left" \
  "$(sed -n 's/.*"duration_clock": "\([a-z_]*\)".*/\1/p' .harness/run-events.jsonl)" "realtime_s"
assert_no "and then there is no precise duration to report" \
  "$(cat .harness/run-events.jsonl)" '"duration_ms"'
assert_has "the legacy field survives, which is what consumers already read" \
  "$(cat .harness/run-events.jsonl)" '"duration_s"'
done_repo

new_repo; with_gate; with_run
git switch -qc clock-demo
stub_clock backwards
sh scripts/harness/run start clock-demo >/dev/null
staged_gate unit
assert_eq "a wall clock that stepped back is not a fast verification" "$RC" 0
assert_no "so no precise duration is invented" \
  "$(cat .harness/run-events.jsonl)" '"duration_ms"'
assert_no "and no coarse one either: a negative interval measures nothing" \
  "$(cat .harness/run-events.jsonl)" '"duration_s"'
assert_has "the verification itself is recorded, as it must be" \
  "$(cat .harness/run-events.jsonl)" '"outcome": "pass"'
done_repo

new_repo; with_gate; with_run
git switch -qc clock-demo
stub_clock perl_dies
sh scripts/harness/run start clock-demo >/dev/null
staged_gate unit
assert_eq "a clock that breaks after the probe costs a measurement, not the gate" "$RC" 0
assert_file "and the stamp is written" "$R/.harness/stamp"
assert_has "the verification is still recorded" \
  "$(cat .harness/run-events.jsonl)" '"outcome": "pass"'
assert_no "without a precise duration nobody measured" \
  "$(cat .harness/run-events.jsonl)" '"duration_ms"'
done_repo

new_repo; with_gate; with_run
git switch -qc clock-demo
stub_clock near_epoch
sh scripts/harness/run start clock-demo >/dev/null
staged_gate unit
assert_eq "a clock still in 1970 does not crash the gate on an octal numeral" "$RC" 0
assert_has "and its interval is measured all the same" \
  "$(cat .harness/run-events.jsonl)" '"duration_ms": 347'
assert_no "with no shell diagnostic leaking into the output" "$OUT" "value too great"
assert_no "nor dash's wording for the same thing" "$OUT" "Illegal number"
done_repo

new_repo; with_gate; with_run
git switch -qc clock-demo
stub_clock busybox
sh scripts/harness/run start clock-demo >/dev/null
staged_gate unit
assert_eq "a date that swallowed %N is not mistaken for a nanosecond clock" \
  "$(sed -n 's/.*"duration_clock": "\([a-z_]*\)".*/\1/p' .harness/run-events.jsonl)" "realtime_s"
assert_no "so it never publishes epoch seconds as milliseconds" \
  "$(cat .harness/run-events.jsonl)" '"duration_ms"'
done_repo

new_repo; with_gate; with_run
git switch -qc clock-demo
stub_clock date_dies
sh scripts/harness/run start clock-demo >/dev/null
staged_gate unit
assert_eq "a date that fails after the probe costs a measurement, not the gate" "$RC" 0
assert_file "and the stamp is written" "$R/.harness/stamp"
assert_has "the verification is still recorded" \
  "$(cat .harness/run-events.jsonl)" '"outcome": "pass"'
assert_no "without a precise duration nobody measured" \
  "$(cat .harness/run-events.jsonl)" '"duration_ms"'
done_repo


new_repo; with_gate; with_run
git switch -qc clock-demo
stub_clock realtime_ns
sh scripts/harness/run start clock-demo >/dev/null
printf '#!/bin/sh\nexit 9\n' > scripts/harness/run
staged_gate unit
assert_eq "measuring the duration still cannot cost a verification" "$RC" 0
assert_file "and the stamp is written regardless" "$R/.harness/stamp"
done_repo

fi # want clock
if want floor; then
# ------------------------------------------------- the floor guard ------------
echo ""
echo "the floor guard"

# The markers below are assembled from pieces on purpose. This file is a test
# file inside a code path, so writing them out literally would make this very
# suite trip the guard it is testing on every change that touches it.
SK=skip; ON=only; TSI="@ts-""ignore"; NOQ="# no""qa"; NI="not ""implemented"

# A repository whose harness is committed on master, on a branch with a run open:
# the shape of a real project mid-task, so nothing the guard sees is setup noise.
floor_repo() {
  new_repo; with_gate; with_run
  mkdir -p src spec
  printf 'export const a = 1;\n' > src/a.ts
  printf 'it("adds", () => {\n  expect(add(1, 1)).toBe(2);\n  expect(add(2, 2)).toBe(4);\n});\n' > spec/a.test.ts
  printf 'it("subtracts", () => {\n  expect(sub(2, 1)).toBe(1);\n});\n' > spec/b.test.ts
  git add . && git commit -qm harness
  git switch -qc phase-17-floor
  sh scripts/harness/run start phase-17-floor >/dev/null
}

floor_repo
printf 'export const b = 2;\n' > src/b.ts
gate unit
assert_eq "a change that lowers nothing passes" "$RC" 0
assert_no "and the guard says nothing" "$OUT" "harness: floor"
assert_has "the guard records that it looked" "$(cat .harness/run-events.jsonl)" '"outcome": "clean"'
done_repo

floor_repo
printf 'it.%s("adds", () => {});\n' "$SK" >> spec/a.test.ts
gate unit
assert_eq "a skipped test does not fail the gate - the guard only warns" "$RC" 0
assert_file "and the stamp is written" "$R/.harness/stamp"
assert_has "it names the file and the line" "$OUT" "spec/a.test.ts:5"
assert_has "and what the move was" "$OUT" "skip or focus marker"
assert_has "it records the move against the run" "$(cat .harness/run-events.jsonl)" '"outcome": "weakened"'
assert_has "counted by kind" "$(cat .harness/run-events.jsonl)" '"skip": 1'
done_repo

floor_repo
printf 'it.%s("x", () => {});\n' "$SK" > "spec/with space.test.ts"
gate unit
assert_has "an untracked file whose name holds a space is still read" "$OUT" "spec/with space.test.ts:1"
done_repo

# Seen in a Godot consumer: a test calling the skip method of the domain's own
# Tutorial was reported as a skipped test, and land handed the pull request to the
# owner. Only a test framework's receivers mark a test; on any other object a skip
# or an only is the code under test.
floor_repo
mkdir -p tests
printf 'func test_skip():\n\tTutorial.%s(s)\n' "$SK" > tests/test_tutorial.gd
printf 'playlist.%s();\niterator.%s(2);\nthis.player.%s();\nfoo.test.%s();\n$test.%s();\n' \
  "$SK" "$SK" "$SK" "$ON" "$SK" > spec/d.test.ts
gate --floor
assert_eq "a domain method named skip or only is not a skip marker" "$RC" 0
assert_no "and nothing is reported" "$OUT" "harness: floor"
done_repo

floor_repo
printf 'describe.%s("a", f);\nit.%s("b", f);\ntest.%s("c", f);\ntest.describe.%s("d", f);\nthis.%s();\n' \
  "$SK" "$ON" "$SK" "$SK" "$SK" > spec/e.test.ts
printf 'test.concurrent.%s("e", f);\ncontext.%s("f", f);\nsuite.%s("g", f);\nbench.%s("h", f);\n  test.describe.parallel.%s("i", f);\n' \
  "$ON" "$SK" "$ON" "$SK" "$ON" >> spec/e.test.ts
printf 'test.describe.serial.%s("j", f);\ndescribe.shuffle.%s("k", f);\ntest.sequential.%s("l", f);\n' \
  "$ON" "$SK" "$ON" >> spec/e.test.ts
printf 'test("m", (t) => { t.%s(); });\nspecify.%s("n", f);\nDeno.test.%s("o", f);\nQUnit.module.%s("p");\n' \
  "$SK" "$ON" "$ON" "$ON" >> spec/e.test.ts
printf 'module.%s("q");\nexperiment.%s("r", f);\nlab.test.%s("s", f);\ntest.step.%s("t", f);\n' \
  "$SK" "$SK" "$ON" "$SK" >> spec/e.test.ts
printf 'it.fails.%s("u", f);\ntest.serial.failing.%s("v", f);\nglobalThis.it.%s("w", f);\nQUnit.%s("x", f);\n' \
  "$ON" "$ON" "$SK" "$SK" >> spec/e.test.ts
gate --floor
assert_eq "a test framework's skip or focus is still one" "$RC" 1
n=1
while [ "$n" -le 25 ]; do
  assert_has "spec/e.test.ts line $n is reported" "$OUT" "spec/e.test.ts:$n  "
  n=$((n + 1))
done
done_repo

floor_repo
printf '// %s\nexport const b: number = "x";\n' "$TSI" > src/b.ts
printf 'Never write %s in this project.\n' "$TSI" >> README.md
gate unit
assert_has "a suppression in code is reported" "$OUT" "src/b.ts:1"
assert_has "as a silenced checker" "$OUT" "checker suppressed"
assert_no "the same words in a document are not code" "$OUT" "README.md"
done_repo

floor_repo
printf 'x = 1  %s\n' "$NOQ" > src/c.py
printf 'export function b() { throw new Error("%s"); }\n' "$NI" > src/b.ts
gate unit
assert_has "a python suppression is one too" "$OUT" "src/c.py:1"
assert_has "a stub standing in for the work is reported" "$OUT" "src/b.ts:1"
assert_has "as unfinished" "$OUT" "unfinished work"
done_repo

floor_repo
git rm -q spec/b.test.ts
gate unit
assert_has "a deleted test file is reported" "$OUT" "spec/b.test.ts"
assert_has "as what it is" "$OUT" "test file deleted"
done_repo

floor_repo
printf 'it("adds", () => {\n  expect(add(1, 1)).toBe(2);\n});\n' > spec/a.test.ts
gate unit
assert_has "an assertion removed from a test that stayed is reported" "$OUT" "spec/a.test.ts"
assert_has "with the net count" "$OUT" "1 assertion(s) removed"
done_repo

floor_repo
printf 'it("adds", () => {\n  expect(add(1, 1)).toEqual(2);\n  expect(add(2, 2)).toEqual(4);\n});\n' > spec/a.test.ts
gate unit
assert_no "an assertion rewritten, not removed, is not a lowered bar" "$OUT" "harness: floor"
done_repo

floor_repo
printf 'harness_gates() { :; }\n' >> scripts/harness/config.sh
gate unit
assert_has "a change to the gate's own config is reported" "$OUT" "scripts/harness/config.sh"
assert_has "as the one place a gate can be removed" "$OUT" "gate's own config changed"
done_repo

floor_repo
printf 'it.%s("pre-existing", () => {});\n' "$SK" > spec/old.test.ts
git switch -q master && git add spec/old.test.ts && git commit -qm old && git switch -q phase-17-floor
git merge -q --ff-only master
printf 'export const b = 2;\n' > src/b.ts
gate unit
assert_no "what the base branch already had is not this change's doing" "$OUT" "spec/old.test.ts"
done_repo

# A line added to a hunk that starts with `++` shows as `+++` in the diff, which
# is the shape of a file header. The parser must not take it for one.
floor_repo
printf '++n;\nit.%s("x", () => {});\n' "$SK" >> spec/a.test.ts
gate unit
assert_has "a +++ inside a hunk is content, not a header" "$OUT" "spec/a.test.ts:6"
done_repo

# The guard's own patterns live in core/verify. Written out plainly, they would
# match themselves the day a project puts the gate inside a code path - norma does.
# The skip patterns are read in test files only, so the two copies have to be one
# change: the code-path half never asks them, and the test-file half is the only
# way to ask.
floor_repo
cp "$HOME_DIR/core/verify" src/verify.sh
cp "$HOME_DIR/core/verify" spec/verify.test.sh
gate --floor
assert_no "the gate does not trip on its own patterns" "$OUT" "src/verify.sh"
assert_no "nor on its skip patterns, read as a test file" "$OUT" "spec/verify.test.sh"
done_repo

floor_repo
printf 'it.%s("adds", () => {});\n' "$SK" >> spec/a.test.ts
gate --floor
assert_eq "--floor alone exits 1 when the bar was lowered" "$RC" 1
assert_has "printing the same report" "$OUT" "spec/a.test.ts:5"
assert_no "it runs no test" "$OUT" "STUB"
assert_nofile "it writes no stamp" "$R/.harness/stamp"
assert_eq "and records nothing - the reviewer reads it, the author's run does not" \
  "$(wc -l < .harness/run-events.jsonl | tr -d ' ')" "0"
done_repo

floor_repo
git branch -qm master trunk
printf 'it.%s("adds", () => {});\n' "$SK" >> spec/a.test.ts
gate --floor
assert_eq "--floor exits 2 when there is no base to compare with" "$RC" 2
assert_has "and says so instead of reading as clean" "$OUT" "could not check"
assert_has "with no base it names that as the reason" "$OUT" "no base branch"
gate unit
assert_eq "the gate still passes when the guard cannot look" "$RC" 0
assert_has "but it says so" "$OUT" "could not check"
assert_has "and records it" "$(cat .harness/run-events.jsonl)" '"outcome": "unchecked"'
done_repo

# Found by review: a user's git config reshapes the diff the parser reads. With
# mnemonic prefixes every path arrived as `w/src/...` and no code path matched;
# with the default quotepath a non-ASCII name arrived quoted and matched nothing.
floor_repo
git config diff.mnemonicPrefix true
printf '// %s\n' "$TSI" >> src/a.ts
gate --floor
assert_has "a user's diff prefixes do not hide a suppression" "$OUT" "src/a.ts:2"
done_repo

floor_repo
printf '// %s\n' "$TSI" > "src/$(printf '\303\251').ts"
git add . && git commit -qm accent
gate --floor
assert_has "a non-ASCII file name is read, not quoted past the patterns" "$OUT" "src/$(printf '\303\251').ts:1"
done_repo

# A rename out of the test names stops the test running exactly as a deletion
# does, and a pure rename carries no ---/+++ lines at all.
floor_repo
git mv spec/b.test.ts src/b.txt
gate --floor
assert_has "a test renamed out of the test names reads as deleted" "$OUT" "spec/b.test.ts"
done_repo

floor_repo
: > spec/empty.test.ts
git add . && git commit -qm empty
git switch -q master && git merge -q --ff-only phase-17-floor && git switch -q phase-17-floor
git rm -q spec/empty.test.ts
gate --floor
assert_has "deleting an empty test file is still a deletion" "$OUT" "spec/empty.test.ts"
done_repo

# The reviewer may not read the author's run log, so the one exception has to be
# written where the reviewer looks, and the author has to be told to answer it.
assert_has "the review is allowed the guard's list, and only that" \
  "$(cat "$HOME_DIR/skills/adversarial-review/SKILL.md")" 'Neither is `scripts/harness/verify --floor`'
assert_has "run-task tells the author each floor line needs a reason" \
  "$(cat "$HOME_DIR/skills/run-task/SKILL.md")" "**floor guard**"

floor_repo
printf 'it.%s("adds", () => {});\n' "$SK" >> spec/a.test.ts
gate --docs-only
assert_no "--docs-only refuses before the guard ever runs" "$OUT" "harness: floor"
done_repo

fi # want floor
if want hook; then
# ---------------------------------------------------------- the hook ----------
echo ""
echo "the pre-commit hook"

# The four tests below write a stamp of the 0.28.0 shape by hand, so since 0.29.0
# they pin the compatibility path: a stamp a 0.28.0 gate wrote is still judged on
# the rules it was written for. The v2 stamp's own tests follow them.
new_repo
mkdir -p .githooks && cp "$HOME_DIR/core/pre-commit" .githooks/pre-commit
chmod +x .githooks/pre-commit
git switch -q -c feature-branch
mkdir -p .harness src
printf '2026-01-01 10:00:00 | feature-branch | spec/thing.test.ts another/one\n' > .harness/verified
touch -t 202601011000 .harness/verified
echo 'x' > src/late.ts
git add src/late.ts
set +e
OUT=$(.githooks/pre-commit 2>&1); RC=$?
set -e
assert_eq "refuses a commit whose stamp predates the staged files" "$RC" 1
assert_has "and hands back the previous selection, ready to paste" "$OUT" "scripts/harness/verify spec/thing.test.ts another/one"
assert_no "so no placeholder is left for somebody to remember" "$OUT" "<the tests"
done_repo

new_repo
mkdir -p .githooks && cp "$HOME_DIR/core/pre-commit" .githooks/pre-commit
chmod +x .githooks/pre-commit
git switch -q -c feature-branch
mkdir -p .harness src
printf '2026-01-01 10:00:00 | feature-branch | docs-only\n' > .harness/verified
touch -t 202601011000 .harness/verified
echo 'x' > src/late.ts
git add src/late.ts
set +e
OUT=$(.githooks/pre-commit 2>&1); RC=$?
set -e
assert_eq "still refuses when the stale run was docs-only" "$RC" 1
assert_has "and then asks for a real test selection" "$OUT" "<the tests that touch this task>"
done_repo

new_repo
mkdir -p .githooks scripts/harness && cp "$HOME_DIR/core/pre-commit" .githooks/pre-commit
chmod +x .githooks/pre-commit
cp "$HOME_DIR/test/fixtures/config.sh" scripts/harness/config.sh
git switch -q -c feature-branch
mkdir -p .harness src
echo 'x' > src/late.ts
git add src/late.ts
printf '2027-01-01 10:00:00 | feature-branch | docs-only\n' > .harness/verified
touch -t 202701011000 .harness/verified
set +e
OUT=$(.githooks/pre-commit 2>&1); RC=$?
set -e
assert_eq "refuses code committed against a docs-only stamp" "$RC" 1
assert_has "explaining that it vouches for no test" "$OUT" "vouches for no test"
assert_has "and naming the code being smuggled" "$OUT" "src/late.ts"
done_repo

# The hook reads the same HARNESS_CODE_PATHS as the gate and must read it the same
# way. While only the gate understood a file at the root, a docs-only stamp still
# let that file through the hook - the two disagreeing is worse than the original
# hole, because one of them says the commit was checked.
new_repo
mkdir -p .githooks scripts/harness && cp "$HOME_DIR/core/pre-commit" .githooks/pre-commit
chmod +x .githooks/pre-commit
cp "$HOME_DIR/test/fixtures/config.sh" scripts/harness/config.sh
printf 'HARNESS_CODE_PATHS="src spec compose.lab.yaml"\n' >> scripts/harness/config.sh
git switch -q -c feature-branch
mkdir -p .harness
echo 'services: {}' > compose.lab.yaml
git add compose.lab.yaml
printf '2027-01-01 10:00:00 | feature-branch | docs-only\n' > .harness/verified
touch -t 202701011000 .harness/verified
set +e
OUT=$(.githooks/pre-commit 2>&1); RC=$?
set -e
assert_eq "the hook refuses a declared root file against a docs-only stamp too" "$RC" 1
assert_has "naming it" "$OUT" "compose.lab.yaml"
done_repo

new_repo
mkdir -p .githooks && cp "$HOME_DIR/core/pre-commit" .githooks/pre-commit
chmod +x .githooks/pre-commit
set +e
OUT=$(.githooks/pre-commit 2>&1); RC=$?
set -e
assert_eq "refuses on the default branch" "$RC" 1
assert_has "naming the branch it refused" "$OUT" "master"
done_repo

# A repository whose harness and two source files are committed on master, the
# hook armed, on a feature branch: commits below go through the real hook, so
# `commit -a` and `commit <paths>` are judged the way git hands them over.
hook_repo() {
  new_repo; with_gate
  mkdir -p .githooks && cp "$HOME_DIR/core/pre-commit" .githooks/pre-commit
  chmod +x .githooks/pre-commit
  printf '.harness/\n' > .gitignore
  mkdir -p src docs && echo 'one' > src/a.ts && echo 'two' > src/b.ts
  git add . && git commit -qm harness
  git config core.hooksPath .githooks
  git switch -qc feature
}

hook_repo
echo 'one more' >> src/a.ts
gate unit
echo 'and another' >> src/a.ts
git add src/a.ts
commit -m late
assert_eq "v2: content edited after verifying is refused" "$RC" 1
assert_has "naming the file" "$OUT" "src/a.ts"
assert_has "saying it was not verified" "$OUT" "content that was not verified"
assert_has "and handing back the command, ready to paste" "$OUT" "scripts/harness/verify unit"
done_repo

hook_repo
echo 'one more' >> src/a.ts
gate unit
touch -t 203001010000 src/a.ts
git add src/a.ts
commit -m touched
assert_eq "v2: a file touched but unchanged is accepted - content, not mtime" "$RC" 0
done_repo

hook_repo
printf 'first\nsecond\n' > src/a.ts
gate unit
# What `git add -p` leaves: a staged blob that is neither the old file nor the
# verified one.
BLOB=$(printf 'first\none\n' | git hash-object -w --stdin)
git update-index --cacheinfo "100644,$BLOB,src/a.ts"
commit -m hunks
assert_eq "v2: hunks staged into a version nobody verified are refused" "$RC" 1
assert_has "naming the file" "$OUT" "src/a.ts"
done_repo

hook_repo
echo 'a2' >> src/a.ts
echo 'b2' >> src/b.ts
gate unit
git add src/a.ts
commit -m first-half
assert_eq "v2: an atomic commit of some of the verified files is accepted" "$RC" 0
assert_has "and the hook says the combination was not verified as a whole" "$OUT" "not verified as a whole"
assert_has "nor its CI" "$OUT" "CI verifies the final head"
git add src/b.ts
commit -m second-half
assert_eq "the rest of the series is accepted too" "$RC" 0
assert_no "and once the commit is the verified tree, there is nothing to warn about" "$OUT" "as a whole"
done_repo

hook_repo
echo 'a2' >> src/a.ts
gate unit
echo 'b2, never verified' >> src/b.ts
commit -m paths src/a.ts
assert_eq "v2: 'commit <paths>' is judged on what it commits, not the dirty tree" "$RC" 0
commit -a -m everything
assert_eq "and 'commit -a' on the unverified file is refused" "$RC" 1
assert_has "naming it" "$OUT" "src/b.ts"
done_repo

hook_repo
echo 'a2' >> src/a.ts
gate unit
commit -a -m all
assert_eq "v2: 'commit -a' of exactly what was verified is accepted" "$RC" 0
done_repo

hook_repo
echo 'a2' >> src/a.ts
echo 'new' > src/new.ts
gate unit
git add src/a.ts
commit -m without-the-new-file
assert_eq "v2: an untracked file verified and not committed does not block" "$RC" 0
done_repo

hook_repo
echo 'a2' >> src/a.ts
gate unit
git switch -qc another
git add src/a.ts
commit -m elsewhere
assert_eq "v2: a stamp made on another branch is refused" "$RC" 1
assert_has "naming both" "$OUT" "made on 'feature', and this is 'another'"
done_repo

hook_repo
echo 'a2' >> src/a.ts
gate unit
ELSEWHERE=$(echo elsewhere | git commit-tree "$(git hash-object -t tree /dev/null)")
sed "s/^base=.*/base=$ELSEWHERE/" .harness/stamp > .harness/stamp.new && mv .harness/stamp.new .harness/stamp
git add src/a.ts
commit -m rebased
assert_eq "v2: a stamp whose base this branch no longer contains is refused" "$RC" 1
assert_has "saying so" "$OUT" "no longer contains"
done_repo

hook_repo
mkdir -p docs && echo '# d' > docs/note.md
echo 'code edited before the docs run' >> src/a.ts
git add docs/note.md
gate --docs-only
assert_eq "--docs-only passes on the staged documentation" "$RC" 0
git add src/a.ts
commit -m smuggled
assert_eq "v2: code in the commit against a docs-only stamp is refused" "$RC" 1
assert_has "although the content is the verified tree" "$OUT" "vouches for no test"
assert_has "naming the code" "$OUT" "src/a.ts"
done_repo

# The impact map is code to the gate (0.31.2, H-1): with part of a change staged,
# --docs-only judges the staged paths alone, so a map added to the commit after
# that run is the hook's to refuse - edited, deleted or renamed away, at the root
# or where HARNESS_IMPACT_MAP puts it.
hook_map_repo() {
  new_repo; with_gate
  mkdir -p .githooks && cp "$HOME_DIR/core/pre-commit" .githooks/pre-commit
  chmod +x .githooks/pre-commit
  printf '.harness/\n' > .gitignore
  mkdir -p src docs maps && echo 'one' > src/a.ts && echo '# d' > docs/a.md
  HMAP=${1:-impact.map}
  [ -z "${1:-}" ] || set_list HARNESS_IMPACT_MAP "$1"
  printf 'uc pay spec/pay.test.ts\npath src/** pay\n' > "$HMAP"
  git add . && git commit -qm harness
  git config core.hooksPath .githooks
  git switch -qc feature
  echo 'more' >> docs/a.md
  git add docs/a.md
}
for HCASE in edit delete rename custom; do
  case $HCASE in
    custom) hook_map_repo maps/area.map ;;
    *) hook_map_repo ;;
  esac
  case $HCASE in
    edit|custom) printf 'path src/** NONE\n' > "$HMAP" ;;
    delete) rm "$HMAP" ;;
    rename) mv "$HMAP" maps/old.map ;;
  esac
  gate --docs-only
  assert_eq "H-1 $HCASE: --docs-only passes on the staged documentation" "$RC" 0
  git add -A
  commit -m "docs and the map"
  assert_eq "H-1 $HCASE: the map added after a partial docs-only run is refused" "$RC" 1
  assert_has "H-1 $HCASE: as code" "$OUT" "vouches for no test"
  assert_has "H-1 $HCASE: naming the map" "$OUT" "    $HMAP"
  done_repo
done
hook_map_repo
gate --docs-only
commit -m "the documentation alone"
assert_eq "H-1: the documentation alone still commits against the docs-only stamp" "$RC" 0
done_repo
# The conservative reading, on purpose: a map the change adds - one the gate does
# not enable yet - is refused too, as the hook cannot tell the two apart.
hook_map_repo
git rm -q --cached impact.map && git -c core.hooksPath=/dev/null commit -qm "no map yet"
git add docs/a.md
gate --docs-only
git add impact.map
commit -m "docs and a new map"
assert_eq "H-1: a map added after a partial docs-only run is refused too" "$RC" 1
assert_has "H-1: naming it" "$OUT" "    impact.map"
done_repo
# The map's path as git names it, and no other spelling: git finds
# maps/area.map for ./maps/area.map too, while the hook and the code paths match
# names as git lists them - so such a map selected while a change to it went
# through as documentation. Now it enables nothing, and the gate asks for the
# whole suite (0.31.2, H-1). The other spellings git never resolved; they stay
# held here all the same.
for HDOT in ./maps/area.map maps//area.map maps/./area.map maps/../maps/area.map; do
  new_repo; with_gate
  printf '.harness/\n' > .gitignore
  mkdir -p src maps spec && echo 'one' > src/a.ts && echo t > spec/pay.test.ts
  printf 'uc pay spec/pay.test.ts\npath src/** pay\n' > maps/area.map
  set_list HARNESS_IMPACT_MAP "$HDOT"
  git add . && git commit -qm harness
  git switch -qc feature
  echo two >> src/a.ts
  gate --explain
  assert_no "H-1: HARNESS_IMPACT_MAP=$HDOT enables no map" "$OUT" "the impact map"
  assert_has "H-1: HARNESS_IMPACT_MAP=$HDOT - the whole suite is required" "$OUT" "no selector enabled"
  done_repo
done
# The hook reads the map's path from its literal line: the default branch's
# config.sh that sets it any other way is one the gate refuses short of --full.
for HFORM in "HARNESS_IMPACT_MAP=maps/area.map" "HARNESS_IMPACT_MAP='maps/area.map'" 'export HARNESS_IMPACT_MAP="maps/area.map"'; do
  new_repo; with_gate
  printf '.harness/\n' > .gitignore
  mkdir -p src docs maps && echo 'one' > src/a.ts && echo '# d' > docs/a.md
  printf 'uc pay spec/pay.test.ts\npath src/** pay\n' > maps/area.map
  printf '%s\n' "$HFORM" >> scripts/harness/config.sh
  git add . && git commit -qm harness
  git switch -qc feature
  echo more >> docs/a.md
  gate --docs-only
  assert_eq "H-1: $HFORM on the default branch refuses --docs-only" "$RC" 2
  assert_has "H-1: $HFORM - saying why" "$OUT" "HARNESS_IMPACT_MAP to something"
  gate --full
  assert_eq "H-1: $HFORM - and --full still runs" "$RC" 0
  done_repo
done

hook_repo
echo '# d' > docs/note.md
gate --docs-only
git add docs/note.md
commit -m docs
assert_eq "v2: documentation against a docs-only stamp is accepted" "$RC" 0
done_repo

# A5 (0.31.2): a literal [slug] in HARNESS_FULL_PATHS matched nothing, so the path
# it names went --docs-only; now the list cannot be read, and the gate says where.
hook_repo
mkdir -p 'app/[slug]' && echo page > 'app/[slug]/page.tsx'
set_list HARNESS_FULL_PATHS 'app/[slug]/page.tsx'
git add -A && git -c core.hooksPath=/dev/null commit -qm "a full trigger with brackets"
echo more > 'app/[slug]/page.tsx'
gate --docs-only
assert_eq "A5: a bracket in HARNESS_FULL_PATHS lets no --docs-only through" "$RC" 2
assert_has "A5: saying the list cannot be read" "$OUT" "HARNESS_FULL_PATHS or HARNESS_SELECT_PATHS holds a pattern that cannot be read"
assert_has "A5: and who names it" "$OUT" "'norma doctor' names it"
done_repo

hook_repo
echo 'a2' >> src/a.ts
gate unit
git add src/a.ts
commit -m verified
commit --amend -m 'a better message'
assert_eq "v2: an amend that brings no content is accepted" "$RC" 0
echo 'a3' >> src/a.ts
git add src/a.ts
commit --amend -m 'with something new'
assert_eq "an amend that brings new content is refused" "$RC" 1
done_repo

# The root commit has no HEAD to compare with: P is the empty tree.
R=$(mktemp -d)
cd "$R"
git init -q -b feature
git config user.email t@example.com
git config user.name Test
git config commit.gpgsign false
with_gate
mkdir -p .githooks && cp "$HOME_DIR/core/pre-commit" .githooks/pre-commit
chmod +x .githooks/pre-commit
git config core.hooksPath .githooks
printf '.harness/\n' > .gitignore
echo seed > README.md
gate unit
git add .
commit -m root
assert_eq "v2: a root commit of the verified tree is accepted" "$RC" 0
done_repo

hook_repo
NL="src/new
line.ts"
for f in "src/with space.ts" 'src/q"uote.ts' "$NL" "src/$(printf '\303\251').ts"; do
  echo 'x' > "$f"
done
gate unit
git add src
commit -m awkward-names
assert_eq "v2: names with a space, a quote, a newline and an accent commit" "$RC" 0
echo 'y' >> "$NL"
echo 'y' >> "src/with space.ts"
gate unit
echo 'z' >> "$NL"
git add src
commit -m one-edited
assert_eq "and an edit after verifying is caught in a name with a newline" "$RC" 1
assert_has "naming it, quoted" "$OUT" 'src/new\nline.ts'
assert_no "and not the one that was verified" "$OUT" "with space"
done_repo

# Content is more than bytes: a mode, a link target, an absence, a directory
# where a file was. Each is accepted as verified and refused once changed after.
hook_repo
chmod +x src/a.ts
gate unit
git add src
commit -m executable
assert_eq "v2: a mode change that was verified is accepted" "$RC" 0
gate unit
chmod -x src/a.ts
git add src
commit -m not-executable
assert_eq "and one made after verifying is refused" "$RC" 1
assert_has "naming the file" "$OUT" "src/a.ts"
done_repo

hook_repo
ln -s a.ts src/l
gate unit
git add src
commit -m link
assert_eq "v2: a symlink that was verified is accepted" "$RC" 0
gate unit
rm src/l && ln -s b.ts src/l
git add src
commit -m retargeted
assert_eq "and one retargeted after verifying is refused" "$RC" 1
assert_has "naming the link" "$OUT" "src/l"
done_repo

hook_repo
git rm -q src/b.ts
gate unit
commit -m deleted
assert_eq "v2: a deletion that was verified is accepted" "$RC" 0
gate unit
git rm -q src/a.ts
commit -m deleted-late
assert_eq "and one made after verifying is refused" "$RC" 1
assert_has "naming the file" "$OUT" "src/a.ts"
done_repo

hook_repo
rm src/a.ts && mkdir src/a.ts && echo 'in' > src/a.ts/in.ts
gate unit
git add -A src
commit -m now-a-directory
assert_eq "v2: a file that became a directory, verified, is accepted" "$RC" 0
done_repo

hook_repo
gate unit
rm src/b.ts && mkdir src/b.ts && echo 'in' > src/b.ts/in.ts
git add -A src
commit -m directory-late
assert_eq "and one that became a directory after verifying is refused" "$RC" 1
assert_has "naming what is inside it" "$OUT" "src/b.ts/in.ts"
done_repo

# A submodule under ignore=all: every diff the hook takes looks at it anyway.
hook_repo
git config --unset core.hooksPath
with_ignored_submodule
git config core.hooksPath .githooks
echo 'a2' >> src/a.ts
gate unit
git -C m checkout -q main
git add src/a.ts
git add -f m
commit -m moved-after-verifying
assert_eq "v2: a submodule moved after verifying is refused, ignore=all notwithstanding" "$RC" 1
assert_has "naming it" "$OUT" "  m"
gate unit
commit -m moved-and-verified
assert_eq "and accepted once the move is verified" "$RC" 0
rm -rf "$SM"
done_repo

hook_repo
git config --unset core.hooksPath
with_ignored_submodule
git config core.hooksPath .githooks
sed 's/^HARNESS_CODE_PATHS=.*/HARNESS_CODE_PATHS="src spec m"/' scripts/harness/config.sh > c.new && mv c.new scripts/harness/config.sh
git add scripts/harness/config.sh && git -c core.hooksPath=/dev/null commit -qm 'm is code'
echo '# d' > docs/note.md
git -C m checkout -q main
git add docs/note.md
gate --docs-only
git add -f m
commit -m docs-and-a-submodule
assert_eq "v2: a submodule that is code, against a docs-only stamp, is refused" "$RC" 1
assert_has "as code" "$OUT" "vouches for no test"
rm -rf "$SM"
done_repo

# Strict, never a fallback: a v2 stamp that says nothing usable refuses, even
# with a perfectly good 0.28.0 stamp beside it.
hook_repo
echo 'a2' >> src/a.ts
gate unit
git add src/a.ts
printf '2027-01-01 10:00:00 | feature | unit\n' > .harness/verified
touch -t 203001010000 .harness/verified
GOOD=$(cat .harness/stamp)
sed 's/^tree=.*/tree=not-a-tree/' .harness/stamp > .harness/s && mv .harness/s .harness/stamp
commit -m malformed
assert_eq "v2: a stamp with a malformed tree is refused" "$RC" 1
assert_has "as unreadable" "$OUT" "cannot be read"
grep -v '^tree=' .harness/stamp > .harness/s && mv .harness/s .harness/stamp
commit -m no-tree
assert_eq "a stamp with no tree is refused, a valid legacy stamp notwithstanding" "$RC" 1
printf '%s\n' "$GOOD" "tree=$(git hash-object -t tree /dev/null)" > .harness/stamp
commit -m two-trees
assert_eq "a stamp that names two trees is refused" "$RC" 1
printf 'garbage\n' > .harness/stamp
commit -m garbage
assert_eq "so is one that is not a v2 stamp at all" "$RC" 1
printf '%s\n' "$GOOD" > .harness/stamp
commit -m good
assert_eq "and the stamp as the gate wrote it is accepted" "$RC" 0
done_repo

# 0.28.0 compatibility: a stamp a 0.28.0 gate wrote still commits, on the rules
# it was written for, until the next minor version.
hook_repo
echo 'a2' >> src/a.ts
git add src/a.ts
mkdir -p .harness
touch -t 202601011000 src/a.ts
printf '2026-01-01 10:00:00 | feature | unit\n' > .harness/verified
commit -m legacy
assert_eq "a 0.28.0 stamp newer than the staged files still commits" "$RC" 0
assert_has "saying it is not bound to content" "$OUT" "not bound to content"
done_repo

hook_repo
echo 'a2' >> src/a.ts
git add src/a.ts
mkdir -p .harness
: > .harness/verified
commit -m empty
assert_eq "an empty .harness/verified is refused" "$RC" 1
assert_has "as no stamp a gate wrote" "$OUT" "not one a gate wrote"
printf '2026-01-01 10:00:00 | feature | unit\nsecond line\n' > .harness/verified
commit -m two-lines
assert_eq "so is one of more than one line" "$RC" 1
printf 'norma.stamp/2\ntree=abc\n' > .harness/verified
commit -m other-shape
assert_eq "and one of any other shape" "$RC" 1
done_repo

# The v2 stamp has a new name so that a hook still on 0.28.0 finds no stamp and
# refuses, rather than reading a v2 stamp as a selection that is never docs-only.
hook_repo
cp "$HOME_DIR/test/fixtures/pre-commit-0.28.0" .githooks/pre-commit
echo 'a2' >> src/a.ts
gate unit
git add src/a.ts
commit -m old-hook
assert_eq "a 0.28.0 hook with only a v2 stamp refuses" "$RC" 1
assert_has "finding no stamp" "$OUT" "No verification on record"
done_repo

# A merge commit is the one commit that cannot be verified under the policy it
# brings in: it does not exist yet, and HEAD is still its first parent, so the gate
# used to judge it by the policy of the commit the branch left the default branch at
# (issue #51). It brings a stricter one: a config.sh that defines the selector and
# answers FULL, so which commit the policy comes from is the whole question.
POLICY_CFG='HARNESS_CODE_PATHS="src spec"
harness_select() { echo "FULL the_default_branchs_policy"; }
harness_gates() { echo "STUB gates"; }
harness_test_selected() { echo "STUB selected: $*"; }
harness_test_all() { echo "STUB all"; }'

# The default branch at $M0 with the hook armed, a feature branch off it, and on the
# default branch $M1 carrying POLICY_CFG - with origin/HEAD and origin/master
# pointed at it, as a clone that has been fetched has them. The commits before the
# tests start bypass the hook: it refuses a commit on the default branch, correctly.
merge_repo() {
  new_repo; with_gate; gate_committed
  mkdir -p .githooks && cp "$HOME_DIR/core/pre-commit" .githooks/pre-commit
  chmod +x .githooks/pre-commit
  printf '.harness/\n' > .gitignore
  mkdir -p src && echo 'a' > src/a.ts
  git add .gitignore .githooks src && git -c core.hooksPath=/dev/null commit -qm base
  M0=$(git rev-parse HEAD)
  git switch -qc feature
  echo 'b' > src/b.ts
  git add src/b.ts && git -c core.hooksPath=/dev/null commit -qm branch
  git switch -q master
  printf '%s\n' "${1:-$POLICY_CFG}" > scripts/harness/config.sh
  git add scripts/harness/config.sh && git -c core.hooksPath=/dev/null commit -qm policy
  M1=$(git rev-parse HEAD)
  git config core.hooksPath .githooks
  git update-ref refs/remotes/origin/master "$M1"
  git symbolic-ref refs/remotes/origin/HEAD refs/remotes/origin/master
  git switch -q feature
}

merge_repo
# The merge is not committed: MERGE_HEAD is there and HEAD is still the first parent.
git merge -q --no-commit --no-edit origin/master
gate unit
assert_eq "a merge commit is verified under the policy it brings in" "$RC" 0
assert_has "which is the full suite that policy asks for" "$OUT" "FULL the_default_branchs_policy"
assert_eq "judged against that commit, not the one the branch left" "$(stamp_field base)" "$M1"
done_repo

merge_repo
git merge -q --no-commit --no-edit origin/master
# The stamp the old gate wrote, reproduced on exactly this tree: moving MERGE_HEAD
# aside makes it compute the authority the way it did with the merge in progress fixed
mv .git/MERGE_HEAD .git/MERGE_HEAD.hidden
gate unit
mv .git/MERGE_HEAD.hidden .git/MERGE_HEAD
assert_eq "the pre-merge authority is what that stamp names" "$(stamp_field base)" "$M0"
commit -m merge
assert_eq "refuses a stamp made against the policy this merge replaces" "$RC" 1
assert_has "naming the authority the commit will have" "$OUT" "this merge brings in $(printf '%.7s' "$M1")'s policy"
assert_has "and the verification to run instead" "$OUT" "scripts/harness/verify unit"
gate unit
commit -m merge
assert_eq "and accepts the one made under it" "$RC" 0
assert_has "which is the full suite it asked for" "$OUT" "harness: verified full"
done_repo

# The branch being merged in shares no history with the default branch, so
# merge-base(default, MERGE_HEAD) is empty and only one base exists: no policy can be
# named. The full suite runs - never the weaker of the two - and the stamp says why
# rather than naming a base it cannot justify.
new_repo; with_gate; gate_committed
mkdir -p .githooks && cp "$HOME_DIR/core/pre-commit" .githooks/pre-commit
chmod +x .githooks/pre-commit
printf '.harness/\n' > .gitignore
git add .gitignore .githooks && git -c core.hooksPath=/dev/null commit -qm ignore
git update-ref refs/remotes/origin/master master
git symbolic-ref refs/remotes/origin/HEAD refs/remotes/origin/master
git switch -qc feature
mkdir -p src && echo 'a' > src/a.ts
git add src/a.ts && git -c core.hooksPath=/dev/null commit -qm code
git switch -q --orphan alien
rm -rf .githooks .gitignore README.md scripts src
echo 'x' > alien.txt
git add alien.txt && git -c core.hooksPath=/dev/null commit -qm alien
git switch -q feature
git config core.hooksPath .githooks
git merge -q --no-commit --allow-unrelated-histories alien
gate unit
assert_eq "a merge of an unrelated history still verifies" "$RC" 0
assert_has "running the full suite, with the reason recorded" "$OUT" "FULL merge_undetermined"
assert_eq "and naming no base, rather than the weaker one" "$(stamp_field base)" "-"
commit -m merge
assert_eq "which is the stamp the hook accepts for that commit" "$RC" 0
done_repo

# A checkout that knows no default branch has no merge authority to compare against,
# so a merge commit falls back to the rule that was there before: the base must be in
# HEAD's history. That is what keeps this from loosening those projects - without it,
# a stamp naming any commit at all would be accepted for a merge.
new_repo; with_gate; gate_committed
# No default branch to find at all: not on origin, and not among the local names
# authority_base and floor_base try.
git branch -m trunk
mkdir -p .githooks && cp "$HOME_DIR/core/pre-commit" .githooks/pre-commit
chmod +x .githooks/pre-commit
git config core.hooksPath .githooks
printf '.harness/\n' > .gitignore
git add .gitignore && git -c core.hooksPath=/dev/null commit -qm ignore
git switch -qc feature
mkdir -p src && echo 'a' > src/a.ts
git add src/a.ts && git -c core.hooksPath=/dev/null commit -qm code
git switch -q trunk
git switch -qc other
echo 'o' > other.txt
git add other.txt && git -c core.hooksPath=/dev/null commit -qm other
OTHER=$(git rev-parse HEAD)
git switch -q feature
git merge -q --no-commit --no-edit other
gate unit
# The base the old authority rule would have accepted, written where a stamp names
# one: it is not in HEAD's history, and the merge does not change that.
sed "s/^base=.*/base=$OTHER/" .harness/stamp > .harness/stamp.new
mv .harness/stamp.new .harness/stamp
commit -m merge
assert_eq "a merge with no default branch still judges the base by ancestry" "$RC" 1
assert_has "naming the base it does not contain" "$OUT" "which this branch no longer contains"
done_repo

# A stamp taken during a merge names the authority the merge brings in, and that
# commit is not an ancestor of HEAD until the merge commit exists: reuse read the
# ancestry rule literally and refused the gate's own evidence. The authority's
# config here declares inert paths and answers the selection, so reuse has
# everything it needs but the base.
MERGE_REUSE_CFG='HARNESS_CODE_PATHS="src spec"
HARNESS_REUSE_INERT_PATHS="docs/**"
harness_select() { echo unit; }
harness_gates() { echo "STUB gates"; }
harness_test_selected() { echo "STUB selected: $*"; }
harness_test_all() { echo "STUB all"; }'

merge_repo "$MERGE_REUSE_CFG"
git merge -q --no-commit --no-edit origin/master
gate unit
assert_eq "a selection during a merge verifies" "$RC" 0
assert_eq "against the authority the merge brings in" "$(stamp_field base)" "$M1"
mkdir -p docs && echo 'note' > docs/note.md
gate --reuse
assert_eq "and reuse accepts that base while the merge is in progress" "$RC" 0
assert_eq "publishing the same base it judged" "$(stamp_field base)" "$M1"
assert_eq "as a reuse" "$(stamp_field mode)" "reused"
done_repo

# The pre-merge base is the other half of that rule, and it stays refused: it is
# the policy this merge replaces, and being an ancestor of HEAD is exactly what it
# is.
merge_repo "$MERGE_REUSE_CFG"
git merge -q --no-commit --no-edit origin/master
mv .git/MERGE_HEAD .git/MERGE_HEAD.hidden
gate unit
mv .git/MERGE_HEAD.hidden .git/MERGE_HEAD
assert_eq "the stamp names the pre-merge authority" "$(stamp_field base)" "$M0"
mkdir -p docs && echo 'note' > docs/note.md
gate --reuse
assert_eq "reuse still refuses a base the merge replaces" "$RC" 2
assert_has "saying the base moved" "$OUT" "the base moved"
done_repo

# A `base=-` stamp is written by a run where no base could be named for it, and by a
# merge whose policy cannot be decided. With no merge in progress and a base nameable
# now, neither holds - and the hook skipped ancestry for a dash, so a hand-planted
# MERGE_HEAD left a stamp behind that it accepted.
new_repo; with_gate; gate_committed
mkdir -p .githooks && cp "$HOME_DIR/core/pre-commit" .githooks/pre-commit
chmod +x .githooks/pre-commit
printf '.harness/\n' > .gitignore
git add .gitignore .githooks && git -c core.hooksPath=/dev/null commit -qm ignore
git update-ref refs/remotes/origin/master master
git symbolic-ref refs/remotes/origin/HEAD refs/remotes/origin/master
git config core.hooksPath .githooks
git switch -qc feature
mkdir -p docs && echo 'note' > docs/note.md
git add docs
# Two heads in MERGE_HEAD: no authority can be named, so the run names no base.
printf '%s\n%s\n' "$(git rev-parse HEAD)" "$(git rev-parse HEAD)" > .git/MERGE_HEAD
gate --docs-only
assert_eq "an undecidable merge authority still verifies" "$RC" 0
assert_eq "and its stamp names no base" "$(stamp_field base)" "-"
rm .git/MERGE_HEAD
commit -m docs
assert_eq "the hook refuses that stamp once the merge is gone" "$RC" 1
assert_has "naming the condition, not a list of causes" "$OUT" "no base could be named for it"
assert_has "and the verification to run instead" "$OUT" "scripts/harness/verify --docs-only"
done_repo

# A checkout that knows no default branch keeps accepting it: there nothing could
# have named a base, so the dash is the honest answer rather than a leftover.
new_repo; with_gate; gate_committed
git branch -m trunk
mkdir -p .githooks && cp "$HOME_DIR/core/pre-commit" .githooks/pre-commit
chmod +x .githooks/pre-commit
git config core.hooksPath .githooks
printf '.harness/\n' > .gitignore
git add .gitignore && git -c core.hooksPath=/dev/null commit -qm ignore
git switch -qc feature
mkdir -p docs && echo 'note' > docs/note.md
gate unit
assert_eq "with no default branch the base is a dash" "$(stamp_field base)" "-"
git add docs && commit -m docs
assert_eq "and the hook accepts it there" "$RC" 0
done_repo

# ------------------------------------------------- a merge commits the hook ----
# Git runs `pre-merge-commit` - not `pre-commit` - when a merge succeeds without
# conflicts and is about to make the merge commit. Norma installs one that always
# refuses (#57): the index already holds the merge result and no stamp names it.
# Git leaves the merge in progress, so the covered route finishes it - verify the
# merged tree, then `git commit`, which runs `pre-commit` with MERGE_HEAD.
echo ""
echo "the merge hook"

merge_repo() {
  new_repo; with_gate
  mkdir -p .githooks
  cp "$HOME_DIR/core/pre-commit" .githooks/pre-commit
  cp "$HOME_DIR/core/pre-merge-commit" .githooks/pre-merge-commit
  chmod +x .githooks/pre-commit .githooks/pre-merge-commit
  printf '.harness/\n' > .gitignore
  mkdir -p src && echo one > src/a.ts
  git add . && git commit -qm harness
  git config core.hooksPath .githooks
  # A default branch the feature branch will merge in. `origin/master` names the
  # authority, and the merge brings in no newer policy, so a stamp taken before it
  # is the one the merge commit is judged against.
  git update-ref refs/remotes/origin/master master
  git symbolic-ref refs/remotes/origin/HEAD refs/remotes/origin/master
  git switch -qc feature
  echo two > src/b.ts && git add src/b.ts
  git -c core.hooksPath=/dev/null commit -qm feature
  git switch -q master
  echo three > src/c.ts && git add src/c.ts
  git -c core.hooksPath=/dev/null commit -qm master-moves
  git switch -q feature
}

merge_repo
gate unit
MERGED_BEFORE=$(git rev-parse HEAD)
set +e
OUT=$(git merge --no-ff --no-edit master 2>&1)
RC=$?
set -e
assert_eq "a merge without conflicts is refused" "$RC" 1
assert_has "saying the merge commits only after verification" "$OUT" "a merge is committed only after verification"
assert_has "and how to finish it" "$OUT" "git commit"
assert_eq "and creates no commit" "$(git rev-parse HEAD)" "$MERGED_BEFORE"
assert_file "leaving the merge in progress" .git/MERGE_HEAD
gate unit
assert_eq "the merged tree verifies" "$RC" 0
git commit -q --no-edit
assert_eq "and git commit completes the merge" "$(git rev-list --parents -n 1 HEAD | wc -w | tr -d ' ')" "3"
done_repo

# A fast-forward makes no commit, so git never asks the hook. It must keep working.
merge_repo
git switch -qc behind master~1
set +e
OUT=$(git merge --ff-only master 2>&1)
RC=$?
set -e
assert_eq "a fast-forward is not affected" "$RC" 0
assert_eq "and it does make the --no-commit route unnecessary" \
  "$(git rev-parse HEAD)" "$(git rev-parse master)"
done_repo

# The always-refusing hook is written once. A project may have its own, and the
# harness never takes over a file it did not write.
new_repo
echo '{}' > package.json
mkdir -p .githooks && printf '#!/bin/sh\nexit 0\n' > .githooks/pre-merge-commit
cp .githooks/pre-merge-commit "$R.mine"
"$NORMA" install --profile node >/dev/null
if cmp -s .githooks/pre-merge-commit "$R.mine"; then
  ok "install keeps a project's own pre-merge-commit"
else
  no "install keeps a project's own pre-merge-commit" "$(cat .githooks/pre-merge-commit)"
fi
rm -f .githooks/pre-merge-commit
"$NORMA" upgrade >/dev/null 2>&1
assert_file "upgrade writes it to a project installed before it existed" .githooks/pre-merge-commit
assert_eq "executable, or git skips it" \
  "$([ -x .githooks/pre-merge-commit ] && echo yes)" "yes"
done_repo

fi # want hook

# The selector, trusted and reuse groups share this helper block: reuse reads
# `last_event`, and trusted re-runs the selector's suite under dash. Nothing else
# uses any of it, so the guard names all three - a change here selects those
# three, instead of the whole suite.
if want selector || want trusted || want reuse; then
# ------------------------------------------------ the project's selector (P2) ----
# A config whose selector writes what it read to $SIG/selector.in and answers
# with $SIG/answer - or fails while $SIG/fail exists. Both live outside the
# repository: a file written inside it would change the tree.
SEL_CFG='HARNESS_CODE_PATHS="src spec"
HARNESS_FULL_PATHS="**.lock"
HARNESS_SELECT_PATHS="tools/select/**"
harness_gates() { echo "STUB gates"; }
harness_test_selected() { echo "STUB selected: $*"; }
harness_test_all() { echo "STUB all"; }
harness_select() {
  cat > "$SIG/selector.in"
  [ ! -f "$SIG/fail" ] || return 1
  cat "$SIG/answer"
}'

# A repository whose harness - that selector, the hook armed - is committed on
# master, the authority, and a feature branch to change things on.
sel_repo() {
  new_repo; with_gate; with_run
  SIG=$(mktemp -d); export SIG
  printf 'spec/a.test.ts\n' > "$SIG/answer"
  printf '%s\n' "$SEL_CFG" > scripts/harness/config.sh
  mkdir -p .githooks && cp "$HOME_DIR/core/pre-commit" .githooks/pre-commit
  chmod +x .githooks/pre-commit
  printf '.harness/\n' > .gitignore
  mkdir -p src docs && echo one > src/a.ts && echo two > src/b.ts
  git add . && git commit -qm harness
  git config core.hooksPath .githooks
  git switch -qc feature
}
done_sel() { rm -rf "$SIG"; done_repo; }
last_event() { tail -n 1 .harness/run-events.jsonl; }
# Opens a run context, so the gate's events are recorded.
with_ctx() { sh scripts/harness/run start feature >/dev/null; }
# The selector answers $1 (printf format) to a change in src/a.ts.
sel_answer() {
  sel_repo; with_ctx
  echo changed >> src/a.ts
  printf '%b' "$1" > "$SIG/answer"
  gate --changed
}
fi # want selector trusted reuse

selector_suite() {
if want selector; then
echo ""
echo "the project's selector (under $VSH)"

# Not enabled: the fixture defines no selector.
new_repo; with_gate; with_run
printf '.harness/\n' > .gitignore
git add . && git commit -qm harness
git switch -qc feature
sh scripts/harness/run start feature >/dev/null
mkdir -p src && echo x > src/a.ts
gate unit
BEFORE=$(cat .harness/stamp)
gate --changed
assert_eq "--changed with no selector enabled is refused" "$RC" 2
assert_has "saying what to define" "$OUT" "define harness_select"
assert_eq "and the stamp is left as it was" "$(cat .harness/stamp)" "$BEFORE"
gate unit
assert_has "a named run without a selector runs what was named" "$OUT" "STUB selected: unit"
assert_no "and nothing is computed for it" "$(last_event)" '"computed"'
assert_has "it is recorded as named" "$(last_event)" '"source": "named"'
done_repo

# Enabled only in the working tree: the authority's word is the one that counts.
new_repo; with_gate
printf '.harness/\n' > .gitignore
git add . && git commit -qm harness
git switch -qc feature
SIG=$(mktemp -d); export SIG
printf '%s\n' "$SEL_CFG" > scripts/harness/config.sh
printf 'spec/a.test.ts\n' > "$SIG/answer"
gate --changed
assert_eq "a selector the change itself defines enables nothing" "$RC" 2
gate unit
assert_eq "and does not widen a named run either" "$(printf '%s\n' "$OUT" | grep 'STUB selected')" "STUB selected: unit"
done_sel

# The trusted config is read in a shell with an empty environment: a selector the
# authority defines only when a variable is set does not see the caller's.
new_repo; with_gate
printf '.harness/\n' > .gitignore
printf '[ -z "${LEAKED:-}" ] || harness_select() { echo spec/a.test.ts; }\n' >> scripts/harness/config.sh
git add . && git commit -qm harness
git switch -qc feature
mkdir -p src && echo x > src/a.ts
set +e; OUT=$(LEAKED=1 $VSH scripts/harness/verify --changed 2>&1); RC=$?; set -e
assert_eq "the trusted config inherits nothing from the caller's environment" "$RC" 2
assert_has "so no selector is enabled" "$OUT" "define harness_select"
done_repo

# Enabled by the authority, missing from the working tree without config.sh
# changing - here, by the environment it is sourced in: still full.
new_repo; with_gate
printf '.harness/\n' > .gitignore
printf '[ -n "${NO_SELECTOR:-}" ] || harness_select() { echo spec/a.test.ts; }\n' >> scripts/harness/config.sh
git add . && git commit -qm harness
git switch -qc feature
mkdir -p src && echo x > src/a.ts
set +e; OUT=$(NO_SELECTOR=1 $VSH scripts/harness/verify --changed 2>&1); RC=$?; set -e
assert_eq "a selector enabled by the authority and missing here runs full" "$(stamp_field selection)" "FULL selector_missing"
done_repo

sel_repo; with_ctx
echo changed >> src/a.ts
gate --changed
assert_eq "--changed runs the selection the selector computes" "$RC" 0
assert_has "the targets it answered reach the runner" "$OUT" "STUB selected: spec/a.test.ts"
assert_no "and the full suite does not run" "$OUT" "STUB all"
assert_eq "the stamp says changed" "$(stamp_field mode)" "changed"
assert_eq "with one target line per target" "$(stamp_field target)" "spec/a.test.ts"
assert_eq "and the base is the authority commit" "$(stamp_field base)" "$(git rev-parse master)"
assert_has "the final line says it is a selection, not the suite" "$OUT" \
  "a selection of 1 targets against $(git rev-parse master | cut -c1-7), not the full suite"
assert_no "and says no policy changed" "$OUT" "config.sh differs"
assert_has "the event's source is changed" "$(last_event)" '"source": "changed"'
assert_has "it counts what the selector computed" "$(last_event)" '"computed": 1'
assert_has "the policy that ran is the default branch's" "$(last_event)" '"policy": "same"'
assert_has "read from the authority" "$(last_event)" '"trust": "authority"'
assert_eq "the selector read the change set" "$(cat "$SIG/selector.in")" "$(printf 'M\tsrc/a.ts')"
STAMP=$(cat .harness/stamp)
gate --files
assert_eq "--files prints exactly what the selector read" "$OUT" "$(cat "$SIG/selector.in")"
assert_eq "--files leaves the stamp in place" "$(cat .harness/stamp)" "$STAMP"
gate --floor
assert_eq "so does --floor" "$(cat .harness/stamp)" "$STAMP"
gate --files extra
assert_eq "--files takes no argument" "$RC" 2
git add src/a.ts
commit -m selected
assert_eq "a commit of what --changed verified is accepted" "$RC" 0
echo again >> src/a.ts
git add src/a.ts
commit -m edited-after
assert_eq "content edited after --changed is refused" "$RC" 1
assert_has "handing back --changed, ready to paste" "$OUT" "  scripts/harness/verify --changed"
done_sel

sel_repo
gate unit
BEFORE=$(cat .harness/stamp)
gate --changed
assert_eq "--changed with nothing changed is refused" "$RC" 2
assert_has "saying there is nothing to verify" "$OUT" "nothing to verify"
assert_eq "and the stamp is left as it was" "$(cat .harness/stamp)" "$BEFORE"
done_sel

sel_repo; with_ctx
echo '# d' > docs/note.md
gate --changed
assert_eq "--changed with nothing that needs tests runs" "$RC" 0
assert_has "the static gates" "$OUT" "STUB gates"
assert_no "and no test" "$OUT" "STUB selected"
assert_nofile "the selector is not even asked" "$SIG/selector.in"
assert_eq "it is recorded as docs-only, which is what it is" "$(stamp_field mode)" "docs-only"
assert_has "its event too" "$(last_event)" '"mode": "docs-only"'
assert_has "saying it came from --changed" "$(last_event)" '"source": "changed"'
git add docs/note.md
commit -m docs
assert_eq "and it commits documentation" "$RC" 0
done_sel

# Every built-in trigger runs the full suite, before anything can narrow it - and
# the selector is never asked.
for trig in scripts/harness/extra.sh .githooks/pre-commit sub/deps.lock tools/select/map.txt; do
  sel_repo; with_ctx
  echo changed >> src/a.ts
  mkdir -p "$(dirname "$trig")" && echo '# x' >> "$trig"
  gate --changed
  assert_eq "$trig in the change runs the full suite" "$(stamp_field mode)" "full"
  assert_eq "  naming it as the reason" "$(stamp_field selection)" "FULL $trig"
  assert_has "  in the event too" "$(last_event)" "\"full_reason\": \"$trig\""
  assert_has "  printed as a fallback" "$OUT" "falls back to the full suite: FULL $trig"
  assert_has "  and the whole suite ran" "$OUT" "STUB all"
  assert_nofile "  without asking the selector" "$SIG/selector.in"
  done_sel
done

# config.sh is under scripts/harness/: the selector that would judge the change
# is part of the change. Removing it there runs the full suite.
sel_repo; with_ctx
echo changed >> src/a.ts
printf '%s\n' 'HARNESS_CODE_PATHS="src spec"' 'harness_gates() { echo "STUB gates"; }' \
  'harness_test_selected() { echo "STUB selected: $*"; }' 'harness_test_all() { echo "STUB all"; }' \
  > scripts/harness/config.sh
gate --changed
assert_eq "a selector enabled on the default branch and deleted here runs full" \
  "$(stamp_field selection)" "FULL scripts/harness/config.sh"
assert_has "a policy that changed is printed" "$OUT" "config.sh differs from the default branch's"
assert_has "and recorded" "$(last_event)" '"policy": "changed"'
done_sel

# A full suite that fails is no verification at all.
sel_repo
echo changed >> src/a.ts
printf 'harness_test_all() { echo "STUB all"; return 1; }\n' >> scripts/harness/config.sh
gate --changed
assert_eq "a fallback to a full suite that fails fails" "$RC" 1
assert_nofile "and stamps nothing" .harness/stamp
done_sel

# C2: a HARNESS_FULL_PATHS or HARNESS_SELECT_PATHS entry outside
# HARNESS_CODE_PATHS, alone in the change, is not documentation.
for trig in sub/deps.lock tools/select/map.txt; do
  sel_repo
  mkdir -p "$(dirname "$trig")" && echo x > "$trig"
  gate --changed
  assert_eq "C2: $trig alone runs --changed in full, not docs-only" "$(stamp_field mode)" "full"
  gate --docs-only
  assert_eq "C2: --docs-only refuses it" "$RC" 2
  assert_has "  naming it" "$OUT" "  $trig"
  assert_has "  and saying both trigger lists need the full suite" "$OUT" \
    "HARNESS_FULL_PATHS and HARNESS_SELECT_PATHS need the full suite"
  echo '# d' > docs/note.md
  git add docs/note.md
  gate --docs-only
  assert_eq "  a docs-only run over the staged docs passes" "$RC" 0
  git add "$trig"
  commit -m smuggled
  assert_eq "C2: and its stamp cannot commit $trig" "$RC" 1
  assert_has "  naming it" "$OUT" "    $trig"
  assert_has "  as needing tests" "$OUT" "vouches for no test"
  done_sel
done

# Trusted ∪ working tree: an entry the change adds applies; one it removes still
# does. Only the entry is staged, so the config change is not what refuses. The
# Cargo.lock at the root is there to be expanded by any reader that globs.
sel_repo
sed 's/^HARNESS_FULL_PATHS=.*/HARNESS_FULL_PATHS="**.lock extra.txt"/' scripts/harness/config.sh > c.new && mv c.new scripts/harness/config.sh
echo x > extra.txt
git add extra.txt
gate --docs-only
assert_eq "a HARNESS_FULL_PATHS entry added in the change applies" "$RC" 2
assert_has "naming it" "$OUT" "extra.txt"
done_sel

sel_repo
echo root > Cargo.lock
git add Cargo.lock && git -c core.hooksPath=/dev/null commit -qm lock
git switch -q master && git merge -q --ff-only feature && git switch -q feature
sed 's/^HARNESS_FULL_PATHS=.*/HARNESS_FULL_PATHS=""/' scripts/harness/config.sh > c.new && mv c.new scripts/harness/config.sh
mkdir -p sub && echo x > sub/x.lock
git add sub/x.lock
gate --docs-only
assert_eq "one the change removes still applies: the default branch's list is trusted" "$RC" 2
assert_has "read with globbing off - a Cargo.lock at the root does not replace '**.lock'" "$OUT" "sub/x.lock"
git reset -q sub/x.lock
echo '# d' > docs/note.md
git add docs/note.md
gate --docs-only
git add sub/x.lock
commit -m smuggled
assert_eq "the hook reads the default branch's list as well" "$RC" 1
assert_has "naming it" "$OUT" "sub/x.lock"
done_sel

new_repo; with_gate
printf 'HARNESS_FULL_PATHS="*.lock"\n' >> scripts/harness/config.sh
printf '.harness/\n' > .gitignore
echo root > Cargo.lock
git add . && git commit -qm harness
git switch -qc feature
echo other > yarn.lock
gate --docs-only
assert_eq "'*.lock' with a Cargo.lock at the root still matches yarn.lock" "$RC" 2
assert_has "naming it" "$OUT" "yarn.lock"
mkdir -p sub && echo x > sub/x.lock && rm yarn.lock
gate --docs-only
assert_eq "and, in GitHub's syntax, '*' does not cross a '/'" "$RC" 0
done_repo

# The selector's answer, validated. Anything but targets runs the full suite,
# with the reason.
sel_repo; with_ctx
echo changed >> src/a.ts
: > "$SIG/fail"
gate --changed
assert_eq "a selector that fails runs the full suite" "$(stamp_field selection)" "FULL selector_failed"
assert_eq "and passes when the suite does" "$RC" 0
assert_has "recorded as FULL" "$(last_event)" '"computed": "FULL"'
assert_has "with the reason" "$(last_event)" '"full_reason": "selector_failed"'
done_sel
sel_answer ''
assert_eq "an empty answer runs the full suite" "$(stamp_field selection)" "FULL selector_empty"
done_sel
sel_answer 'spec/a\n-x\n'
assert_eq "a target that starts with '-' is invalid" "$(stamp_field selection)" "FULL selector_invalid"
assert_no "and never reaches the runner" "$OUT" "STUB selected"
done_sel
sel_answer '--passWithNoTests\n'
assert_eq "--passWithNoTests is not a target" "$(stamp_field selection)" "FULL selector_invalid"
done_sel
sel_answer 'spec/a\033[0m\n'
assert_eq "a control character is invalid" "$(stamp_field selection)" "FULL selector_invalid"
done_sel
sel_answer 'spec/a\n\nspec/b\n'
assert_eq "an empty line is invalid" "$(stamp_field selection)" "FULL selector_invalid"
done_sel
sel_answer 'FULL\n'
assert_eq "a bare FULL is invalid" "$(stamp_field selection)" "FULL selector_invalid"
done_sel
sel_answer 'spec/a\nFULL unknown:x\n'
assert_eq "FULL beside a target is invalid" "$(stamp_field selection)" "FULL selector_invalid"
done_sel
sel_answer 'FULL unknown:src/odd.bin\n'
assert_eq "FULL with a reason runs the full suite for that reason" "$(stamp_field selection)" "FULL unknown:src/odd.bin"
assert_has "recorded" "$(last_event)" '"full_reason": "unknown:src/odd.bin"'
done_sel
sel_answer 'spec/a.test.ts\nspec/b.test.ts\n'
assert_has "an answer of two targets runs both" "$OUT" "STUB selected: spec/a.test.ts spec/b.test.ts"
assert_has "and the final line counts them" "$OUT" "a selection of 2 targets"
done_sel

# The change set: renames, deletions, untracked files, awkward names.
sel_repo
git mv src/a.ts src/renamed.ts
git rm -q src/b.ts
echo new > src/new.ts
NL="src/new
line.ts"
echo x > "$NL"
gate --files
assert_has "a rename is the old name deleted" "$OUT" "$(printf 'D\tsrc/a.ts')"
assert_has "and the new one added" "$OUT" "$(printf 'A\tsrc/renamed.ts')"
assert_has "a deletion is listed" "$OUT" "$(printf 'D\tsrc/b.ts')"
assert_has "an untracked file is an addition" "$OUT" "$(printf 'A\tsrc/new.ts')"
assert_has "a name with a newline is quoted" "$OUT" "$(printf 'A\t"src/new\\nline.ts"')"
done_sel

# The authority, through each ref the floor guard knows - and none.
for ref in origin/HEAD origin/main origin/master; do
  sel_repo
  MASTER=$(git rev-parse master)
  git branch -qm master trunk
  case $ref in
    origin/HEAD)
      git update-ref refs/remotes/origin/trunk "$MASTER"
      git symbolic-ref refs/remotes/origin/HEAD refs/remotes/origin/trunk ;;
    *) git update-ref "refs/remotes/$ref" "$MASTER" ;;
  esac
  echo changed >> src/a.ts
  gate --changed
  assert_eq "the authority is found through $ref" "$(stamp_field base)" "$MASTER"
  assert_eq "  and the selection runs against it" "$(stamp_field mode)" "changed"
  done_sel
done

# With no authority nothing is enabled: the working tree's selector cannot switch
# itself on. --changed refuses, and a named run runs what was named.
sel_repo; with_ctx
git branch -qm master trunk
echo changed >> src/a.ts
gate unit
BEFORE=$(cat .harness/stamp)
gate --changed
assert_eq "with no authority, --changed is refused" "$RC" 2
assert_has "saying there is no authority commit" "$OUT" "no authority commit"
assert_eq "and leaving the stamp as it was" "$(cat .harness/stamp)" "$BEFORE"
assert_no "the working tree's selector is never asked" "$(ls "$SIG")" "selector.in"
gate unit
assert_eq "a named run with no authority passes" "$RC" 0
assert_has "running only what was named" "$OUT" "STUB selected: unit"
assert_no "and not the full suite" "$OUT" "STUB all"
assert_eq "as a selection of it" "$(stamp_field target)" "unit"
assert_no "nothing is computed for it" "$(last_event)" '"computed"'
assert_has "the working tree was all there was to read" "$(last_event)" '"trust": "worktree"'
gate --files
assert_eq "and --files has no change set to print" "$RC" 2
gate --changed --base trunk
assert_eq "--base is not an option" "$RC" 2
gate --base trunk
assert_eq "not even first" "$RC" 2
done_sel

# Named while enabled: named ∪ computed, never less than the selector demands.
sel_repo; with_ctx
echo changed >> src/a.ts
gate spec/b.test.ts
assert_eq "a named run while enabled passes" "$RC" 0
assert_has "it runs the named targets and the computed ones" "$OUT" "STUB selected: spec/b.test.ts spec/a.test.ts"
assert_eq "both are in the stamp" "$(stamp_field target | paste -sd, -)" "spec/b.test.ts,spec/a.test.ts"
assert_eq "as a selection" "$(stamp_field mode)" "selected"
assert_has "the event counts the named" "$(last_event)" '"named": 1'
assert_has "and the computed, separately" "$(last_event)" '"computed": 1'
assert_has "and says it was named" "$(last_event)" '"source": "named"'
gate spec/a.test.ts
assert_eq "a target named and computed runs once" "$(stamp_field target | paste -sd, -)" "spec/a.test.ts"
echo x > sub.lock
gate spec/b.test.ts
assert_eq "a computed FULL makes a named run full" "$(stamp_field mode)" "full"
assert_eq "with the reason" "$(stamp_field selection)" "FULL sub.lock"
done_sel

# Named targets are validated, enabled or not.
new_repo; with_gate
gate unit
BEFORE=$(cat .harness/stamp)
gate --foo
assert_eq "an unknown option is a usage error" "$RC" 2
gate unit --foo
assert_eq "a named '--foo' is refused" "$RC" 2
assert_has "saying why" "$OUT" "starts with '-'"
gate "unit
target=forged"
assert_eq "a named target with a newline is refused" "$RC" 2
assert_has "as a control character" "$OUT" "control character"
gate FULL
assert_eq "a named FULL is refused" "$RC" 2
assert_has "pointing at --full" "$OUT" "--full"
gate ""
assert_eq "an empty target is refused" "$RC" 2
assert_eq "and none of them touches the stamp" "$(cat .harness/stamp)" "$BEFORE"
done_repo

# A submodule's moved pointer is part of the change --docs-only judges, staged or
# not, ignore=all notwithstanding.
new_repo; with_gate
printf '.harness/\n' > .gitignore
sed 's/^HARNESS_CODE_PATHS=.*/HARNESS_CODE_PATHS="src spec m"/' scripts/harness/config.sh > c.new && mv c.new scripts/harness/config.sh
git add . && git commit -qm harness
with_ignored_submodule
git switch -qc feature
git -C m checkout -q main
gate --docs-only
assert_eq "--docs-only sees a moved submodule that is code" "$RC" 2
assert_has "naming it" "$OUT" "  m"
git add -f m
gate --docs-only
assert_eq "staged, too" "$RC" 2
rm -rf "$SM"
done_repo

# The harness and the hook need tests: an upgrade changes the gate itself, so it
# cannot pass as documentation.
new_repo; with_gate
printf '.harness/\n' > .gitignore
git add . && git commit -qm harness
git switch -qc upgrade
echo '# a newer gate' >> scripts/harness/verify
gate --docs-only
assert_eq "--docs-only refuses a change to the gate itself" "$RC" 2
assert_has "naming it" "$OUT" "scripts/harness/verify"
assert_has "and asking for the full suite" "$OUT" "scripts/harness/verify --full"
gate --full
assert_eq "--full verifies it" "$RC" 0
done_repo

# ---- the impact map: a declarative selector (0.30.0, D1/D2) ----
# The authority (master) holds a map and no harness_select: the map selects.
IMPACT_BASE='uc pay   spec/pay.test.ts
uc price spec/price.test.ts spec/p2.test.ts
path src/pay/**    pay
path src/shared/** pay price
path src/kernel/** FULL
path lib/**        NONE'
map_repo() {
  new_repo; with_gate; with_run
  set_list HARNESS_CODE_PATHS "src spec lib"
  printf '.harness/\n' > .gitignore
  printf '%s\n' "${1:-$IMPACT_BASE}" > impact.map
  mkdir -p src/pay src/shared src/kernel lib
  echo a > src/pay/a.ts; echo b > src/shared/b.ts; echo k > src/kernel/k.ts; echo l > lib/l.ts
  git add -A && git -c core.hooksPath=/dev/null commit -qm harness
  git switch -qc feature
  with_ctx
}

map_repo
echo x >> src/shared/b.ts
gate --changed
assert_eq "a map on the default branch enables --changed with no harness_select" "$RC" 0
assert_has "a shared component selects every use case it belongs to" "$OUT" \
  "STUB selected: spec/pay.test.ts spec/price.test.ts spec/p2.test.ts"
assert_eq "recorded as a selection" "$(stamp_field mode)" "changed"
assert_has "the event counts what the map computed" "$(last_event)" '"computed": 3'
gate unit
assert_has "a named run gets the map's targets too" "$OUT" \
  "STUB selected: unit spec/pay.test.ts spec/price.test.ts spec/p2.test.ts"
done_repo

map_repo
echo x >> src/pay/a.ts
BEFORE=$(cat .harness/run-events.jsonl 2>/dev/null || :)
gate --explain
assert_eq "--explain answers" "$RC" 0
assert_has "it names each path's use cases and the map they come from" "$OUT" "src/pay/a.ts: base:pay head:pay"
assert_has "and the selection" "$OUT" "selection: spec/pay.test.ts"
assert_no "it runs nothing" "$OUT" "STUB"
assert_nofile "and leaves no stamp" .harness/stamp
assert_eq "nor an event" "$(cat .harness/run-events.jsonl 2>/dev/null || :)" "$BEFORE"
mkdir -p src/new && echo n > src/new/n.ts
gate --explain
assert_has "it says why a path goes full" "$OUT" "src/new/n.ts: no rule of the base classifies it -> FULL unmapped:src/new/n.ts"
assert_has "and the answer" "$OUT" "selection: FULL unmapped:src/new/n.ts"
gate --changed
assert_eq "a code path no rule maps runs the full suite" "$(stamp_field selection)" "FULL unmapped:src/new/n.ts"
assert_has "the full suite, said" "$OUT" "STUB all"
done_repo

map_repo
echo x >> src/kernel/k.ts
gate --changed
assert_eq "a FULL rule runs the full suite" "$(stamp_field selection)" "FULL full:src/kernel/**"
done_repo

# NONE: the base's floor, and with no floor, the full suite. Never an empty run.
map_repo
echo x >> lib/l.ts
gate --changed
assert_eq "a NONE path with no floor in the base runs the full suite" "$(stamp_field selection)" "FULL floor:lib/l.ts"
done_repo
map_repo "$IMPACT_BASE
floor spec/smoke.test.ts"
echo x >> lib/l.ts
gate --changed
assert_has "with a floor, a NONE path runs the floor" "$OUT" "STUB selected: spec/smoke.test.ts"
done_repo

# Only the base can say code reaches no use case: a NONE the change adds for its
# own new code classifies nothing.
map_repo "$IMPACT_BASE
floor spec/smoke.test.ts"
mkdir -p src/new && echo n > src/new/n.ts
printf 'path src/new/** NONE\n' >> impact.map
gate --explain
assert_has "a head NONE does not classify a path the base does not" "$OUT" "FULL unmapped:src/new/n.ts"
gate --changed
assert_has "and the change runs the full suite" "$(stamp_field selection)" "FULL "
done_repo

# A head rule naming use cases for a path the base declares NONE adds them to the
# base's floor; it never takes the floor away.
map_repo "$IMPACT_BASE
floor spec/smoke.test.ts"
echo x >> lib/l.ts
printf 'path lib/** pay\n' >> impact.map
gate --changed
assert_has "a head rule on a base NONE path keeps the base's floor" "$OUT" "spec/smoke.test.ts"
assert_has "and adds its own use cases" "$OUT" "spec/pay.test.ts"
done_repo

# A head rule naming use cases does classify a new component: it raises the bar.
map_repo
mkdir -p src/new && echo n > src/new/n.ts
printf 'path src/new/** price\n' >> impact.map
gate --changed
assert_has "a new component the change maps runs its use cases, not the suite" "$OUT" \
  "STUB selected: spec/price.test.ts spec/p2.test.ts"
done_repo

# A map the change edits never lowers its own obligations: the base's selection
# stands whatever the head says.
map_repo
echo x >> src/shared/b.ts
sed 's|^uc price.*|uc price spec/price.test.ts|; s|^path src/shared/\*\*.*|path src/shared/** pay|' \
  impact.map > impact.new && mv impact.new impact.map
gate --explain
assert_has "the head's narrower rule is read" "$OUT" "src/shared/b.ts: base:pay base:price head:pay"
gate --changed
assert_has "and the base's targets still run" "$OUT" "spec/p2.test.ts"
assert_has "with the rest of the selection" "$OUT" "spec/pay.test.ts"
done_repo
map_repo
echo x >> src/shared/b.ts
printf 'path src/shared/** NONE\nfloor spec/smoke.test.ts\n' > impact.map
gate --changed
assert_has "a head that rewrites the map cannot drop the base's rules" "$(stamp_field selection)" "FULL"
done_repo
map_repo
echo x >> src/pay/a.ts
git rm -q impact.map
gate --changed
assert_has "nor delete it" "$(stamp_field selection)" "FULL impact_map:base:"
done_repo

# A change to the map is not documentation.
map_repo
printf 'uc audit spec/audit.test.ts\n' >> impact.map
gate --docs-only
assert_eq "--docs-only refuses a change to the map" "$RC" 2
assert_has "naming it" "$OUT" "impact.map"
gate --changed
assert_has "and what its added lines name is selected" "$OUT" "STUB selected: spec/audit.test.ts"
done_repo

# A map that cannot be read whole selects nothing narrower than the suite.
map_repo
echo x >> src/pay/a.ts
printf 'depends pay price\n' >> impact.map
gate --changed
assert_eq "an unknown kind of line in the head is an invalid map" "$(stamp_field selection)" "FULL invalid_map:head:7"
done_repo
for IMPACT_BAD in 'uc pay' 'path src/pay/** nobody' 'uc pay spec/x.test.ts' 'floor' 'path src/[ab]/** pay' 'path src/pay/** FULL pay'; do
  map_repo "$IMPACT_BASE
$IMPACT_BAD"
  echo x >> src/pay/a.ts
  gate --changed
  assert_eq "an invalid base map runs the full suite: $IMPACT_BAD" "$(stamp_field selection)" "FULL invalid_map:base:7"
  done_repo
done

# The map's place is the authority's word.
map_repo
git switch -q master
git mv impact.map deps.map
set_list HARNESS_IMPACT_MAP deps.map
git add -A && git -c core.hooksPath=/dev/null commit -qm moved
git switch -q feature && git reset -q --hard master
echo x >> src/pay/a.ts
gate --changed
assert_has "HARNESS_IMPACT_MAP on the default branch says where the map is" "$OUT" "STUB selected: spec/pay.test.ts"
done_repo

# A map only the change adds enables nothing: a project without one is as before.
new_repo; with_gate
set_list HARNESS_CODE_PATHS "src spec lib"
printf '.harness/\n' > .gitignore
git add -A && git -c core.hooksPath=/dev/null commit -qm harness
git switch -qc feature
printf '%s\n' "$IMPACT_BASE" > impact.map
mkdir -p src/pay && echo a > src/pay/a.ts
gate --changed
assert_eq "a map the change itself adds enables no selector" "$RC" 2
assert_has "saying so" "$OUT" "define harness_select"
gate unit
assert_has "and a named run runs what it names" "$OUT" "STUB selected: unit"
done_repo

# Mode B with the map (0.31.2, Dec-1): land merges on this gate's word, and the map
# computes from the code paths alone - so a path beside the code that is neither
# code nor documentation the authority declares, a fixture a test reads, would
# land with that test never run. Each such path is FULL unmapped, whatever a rule
# of either map says about it.
map_b_repo() {
  map_repo "${1:-$IMPACT_BASE}"
  git switch -q master
  printf '%s\n' 'HARNESS_LAND_VERIFY=local' 'HARNESS_DOCS_ONLY_PATHS="docs/** **/*.md"' \
    'HARNESS_REUSE_INERT_PATHS="reports/**"' ${2:+"$2"} >> scripts/harness/config.sh
  git add -A && git -c core.hooksPath=/dev/null commit -qm authority
  git switch -q feature && git reset -q --hard master
}
map_b_repo
echo x >> src/pay/a.ts
mkdir -p fixtures && echo '{}' > fixtures/users.json
gate --explain
assert_has "mode B, map: a path beside code that is not declared documentation runs the full suite" "$OUT" \
  "harness: selection: FULL unmapped:fixtures/users.json"
assert_has "saying why" "$OUT" \
  "fixtures/users.json: not code, and not documentation the default branch declares -> FULL unmapped:fixtures/users.json"
assert_has "and the ways out" "$OUT" "HARNESS_DOCS_ONLY_PATHS"
gate --changed
assert_eq "--changed runs it full" "$(stamp_field selection)" "FULL unmapped:fixtures/users.json"
assert_has "the full suite, said" "$OUT" "STUB all"
done_repo

map_b_repo
echo x >> src/pay/a.ts
mkdir -p docs && echo guide > docs/guide.md
gate --changed
assert_has "mode B, map: a declared document beside code leaves the map's selection" "$OUT" "STUB selected: spec/pay.test.ts"
assert_eq "recorded as a selection" "$(stamp_field mode)" "changed"
done_repo

# The base's rules do not classify such a path: a NONE there would send it to the
# floor, and a rule naming use cases would select from a map that knows the code.
map_b_repo "$IMPACT_BASE
path fixtures/** pay
path vendor/** NONE
floor spec/smoke.test.ts"
echo x >> src/pay/a.ts
mkdir -p fixtures && echo '{}' > fixtures/users.json
gate --changed
assert_eq "mode B, map: a base rule naming use cases does not classify it" "$(stamp_field selection)" "FULL unmapped:fixtures/users.json"
rm -r fixtures
mkdir -p vendor && echo v > vendor/v.js
gate --changed
assert_eq "nor does a base NONE send it to the floor" "$(stamp_field selection)" "FULL unmapped:vendor/v.js"
done_repo

map_b_repo
echo x >> src/pay/a.ts
echo agents > AGENTS.md
gate --changed
assert_eq "mode B, map: a policy file the list matches is not documentation either" "$(stamp_field selection)" "FULL unmapped:AGENTS.md"
done_repo
map_b_repo
echo x >> src/pay/a.ts
mkdir -p docs && echo t > docs/a.test.md
gate --changed
assert_eq "mode B, map: nor is a name like a test's the list matches" "$(stamp_field selection)" "FULL unmapped:docs/a.test.md"
done_repo
map_b_repo "$IMPACT_BASE" 'HARNESS_DOCS_ONLY_PATHS=""'
echo x >> src/pay/a.ts
mkdir -p docs && echo guide > docs/guide.md
gate --changed
assert_eq "mode B, map: with no list, no document beside code is declared" "$(stamp_field selection)" "FULL unmapped:docs/guide.md"
done_repo
map_b_repo "$IMPACT_BASE" 'HARNESS_DOCS_ONLY_PATHS="docs/[draft"'
echo x >> src/pay/a.ts
mkdir -p fixtures && echo '{}' > fixtures/users.json
gate --explain
assert_has "mode B, map: a list that cannot be read is said as such" "$OUT" "harness: selection: FULL docs_unreadable"
done_repo
map_b_repo
echo x >> src/pay/a.ts
mkdir -p fixtures && echo '{}' > fixtures/users.json
gate unit
assert_has "mode B, map: a named run is held to it too" "$OUT" "STUB all"
done_repo

# A project's own harness_select is asked as before under mode B: it answers for
# every path it is given, code or not.
sel_repo; with_ctx
git switch -q master
printf '%s\n' 'HARNESS_LAND_VERIFY=local' 'HARNESS_DOCS_ONLY_PATHS="docs/**"' >> scripts/harness/config.sh
git add -A && git -c core.hooksPath=/dev/null commit -qm authority
git switch -q feature && git reset -q --hard master
echo changed >> src/a.ts
mkdir -p fixtures && echo '{}' > fixtures/users.json
gate --changed
assert_eq "mode B, a project's harness_select: its answer stands beside a fixture" "$(stamp_field selection)" "spec/a.test.ts"
assert_has "and it was given the fixture" "$(cat "$SIG/selector.in")" "fixtures/users.json"
done_sel

# Outside mode B nothing changes: the map selects from the code.
map_repo
echo x >> src/pay/a.ts
mkdir -p fixtures && echo '{}' > fixtures/users.json
gate --changed
assert_has "outside mode B, a fixture beside code leaves the map's selection" "$OUT" "STUB selected: spec/pay.test.ts"
done_repo

# A reuse asks the selector what the change requires now: an inert path that is
# not declared documentation requires the full suite, which a selection did not run.
map_b_repo
echo x >> src/pay/a.ts
gate --changed
mkdir -p reports && echo r > reports/r.txt
gate --reuse
assert_eq "mode B, map: --reuse of a selection across an undeclared inert path refuses" "$RC" 2
assert_has "saying the full suite is required" "$OUT" "requires the full suite for this change (FULL unmapped:reports/r.txt)"
done_repo

# ---- `sections`: a changed file selects by its own sections (0.30.0) ----
# The authority's map declares one for a stub suite whose sections sit at fixed
# lines, so a test can edit a body, a marker, or the gap between two sections:
#
#   1 #!/bin/sh
#   2 groups="alpha beta partition"
#   3 case ${1:-} in
#   4   --list) printf "%s\n" $groups; exit 0 ;;
#   5 esac
#   6 if want alpha; then
#   7 echo alpha
#   8 fi # want alpha
#   9
#  10 if want beta; then
#  11 echo beta
#  12 fi # want beta
#  13
#  14 if want gamma; then
#  15 echo gamma
#  16 fi # want gamma
#
# gamma is there on purpose: --list does not print it, so a hunk in its body
# proves the unknown-group fallback. `partition` is printed, as the answer
# always carries it.
#
# Written line by line, not as one quoted block: a marker has to start at column
# 0 in the fixture, and a line starting like one in this file would be read as a
# guard by the partition check below.
SEC_MAP='sections test/run.sh'
sec_repo() {
  new_repo; with_gate; with_run
  set_list HARNESS_CODE_PATHS "src test"
  printf '.harness/\n' > .gitignore
  printf '%s\n' "${1:-$SEC_MAP}" > impact.map
  mkdir -p test src && echo one > src/a.ts
  printf '%s\n' \
    '#!/bin/sh' \
    'groups="alpha beta partition"' \
    'case ${1:-} in' \
    '  --list) printf "%s\n" $groups; exit 0 ;;' \
    'esac' \
    'if want alpha; then' \
    'echo alpha' \
    'fi # want alpha' \
    '' \
    'if want beta; then' \
    'echo beta' \
    'fi # want beta' \
    '' \
    'if want gamma; then' \
    'echo gamma' \
    'fi # want gamma' > test/run.sh
  chmod +x test/run.sh
  git add -A && git -c core.hooksPath=/dev/null commit -qm harness
  git switch -qc feature
  with_ctx
}
# Edits the file in place through a temporary the tree never sees half-written.
# `cat` rather than a rename: a rename would replace the file, and with it the
# executable bit the suite is run with. The command names the file itself.
sec_edit() { "$@" > sec.new && cat sec.new > test/run.sh && rm -f sec.new; }

sec_repo
sec_edit sed 's/^echo alpha$/echo alpha changed/' test/run.sh
gate --changed
assert_eq "a hunk inside one section runs" "$RC" 0
assert_has "  that group and partition" "$OUT" "STUB selected: alpha partition"
assert_has "  and the event counts both" "$(last_event)" '"computed": 2'
gate --explain
assert_has "  --explain names the file's sections" "$OUT" "test/run.sh: sections alpha partition"
assert_has "  and gives the selection" "$OUT" "selection: alpha partition"
done_repo

sec_repo
sec_edit sed 's/^echo alpha$/echo alpha changed/; s/^echo beta$/echo beta changed/' test/run.sh
gate --changed
assert_has "hunks in two sections run both" "$OUT" "STUB selected: alpha beta partition"
done_repo

sec_repo
printf 'echo tail\n' >> test/run.sh
gate --explain
assert_has "a line outside every section is FULL, and --explain says why" "$OUT" \
  "test/run.sh: FULL sections_outside:test/run.sh"
gate --changed
assert_eq "  the stamp records the reason" "$(stamp_field selection)" "FULL sections_outside:test/run.sh"
assert_has "  and the whole suite runs" "$OUT" "STUB all"
done_repo

# Nothing of the file runs before every hunk is placed. The `--list` arm touches a
# marker, so the marker is proof: it is there when only a body changed and the
# suite has to be listed, and it is absent when a preamble change next to that
# body edit answered FULL without executing anything.
SEC_MARK=$(mktemp -d)
SEC_RAN="$SEC_MARK/ran"
sec_preamble_repo() {
  new_repo; with_gate; with_run
  set_list HARNESS_CODE_PATHS "src test"
  printf '.harness/\n' > .gitignore
  printf '%s\n' "$SEC_MAP" > impact.map
  mkdir -p test src && echo one > src/a.ts
  printf '%s\n' \
    '#!/bin/sh' \
    'groups="alpha beta partition"' \
    'case ${1:-} in' \
    "  --list) touch $SEC_RAN; printf \"%s\\n\" \$groups; exit 0 ;;" \
    'esac' \
    'if want alpha; then' \
    'echo alpha' \
    'fi # want alpha' \
    '' \
    'if want beta; then' \
    'echo beta' \
    'fi # want beta' > test/run.sh
  chmod +x test/run.sh
  git add -A && git -c core.hooksPath=/dev/null commit -qm harness
  git switch -qc feature
  with_ctx
}

sec_preamble_repo
rm -f "$SEC_RAN"
sec_edit sed 's/^echo beta$/echo beta changed/' test/run.sh
gate --changed
assert_has "a body change lists the suite" "$OUT" "STUB selected: beta partition"
assert_file "  and the preamble runs, marker and all" "$SEC_RAN"
done_repo

sec_preamble_repo
rm -f "$SEC_RAN"
sec_edit sed 's/^echo beta$/echo beta changed/; /--list) touch/ s/$/ # edited/' test/run.sh
gate --changed
assert_eq "a preamble change beside a body change is FULL" "$(stamp_field selection)" \
  "FULL sections_outside:test/run.sh"
assert_nofile "  and nothing of the file ran" "$SEC_RAN"
done_repo
rm -rf "$SEC_MARK"

# A near-marker is body, not a marker: the table reads the shape the suite's own
# partition check reads, nothing after the last word, so the two cannot disagree.
sec_repo
sec_edit sed 's/^if want alpha; then$/if want alpha; then /' test/run.sh
gate --changed
assert_eq "a marker with a trailing space is not a marker" "$(stamp_field selection)" \
  "FULL sections_unbalanced:test/run.sh"
done_repo

sec_repo
# Both of alpha's markers, renamed together: both tables still parse, so the
# reason is the marker line the hunk touches and not the parse of either side.
sec_edit sed 's/^if want alpha; then$/if want delta; then/; s/^fi # want alpha$/fi # want delta/' test/run.sh
gate --changed
assert_eq "a hunk on a marker line is FULL" "$(stamp_field selection)" "FULL sections_marker:test/run.sh"
done_repo

sec_repo
sec_edit sed '/^echo alpha$/d' test/run.sh
gate --changed
assert_has "a pure deletion inside a section selects it" "$OUT" "STUB selected: alpha partition"
done_repo

sec_repo
sec_edit awk 'NR == 7 { print "echo alpha twice" } { print }' test/run.sh
gate --changed
assert_has "a pure insertion inside a section selects it" "$OUT" "STUB selected: alpha partition"
done_repo

sec_repo
sec_edit awk 'NR == 7 { print "if [ -n \"$HOME\" ]; then"; print "echo alpha twice"; print "fi" } { print }' test/run.sh
gate --changed
assert_has "an if/fi pair added inside a body still selects that group" "$OUT" \
  "STUB selected: alpha partition"
done_repo

# A line that changes which group runs code without being one of the two exact
# markers is body to the tables and something else to the shell. Where it sits
# inside a body, the group would be selected and the lines after it would never
# run in that group's verification, so the hunk is `FULL guard`. Verified by the
# review: the shell closes `gate` earlier than the parser believes.
sec_repo
sec_edit awk 'NR == 7 { print "  if want landing; then" } { print }' test/run.sh
gate --explain
assert_has "an indented guard inside a body is FULL, and --explain says why" "$OUT" \
  "test/run.sh: FULL sections_guard:test/run.sh"
gate --changed
assert_eq "  the stamp records the same reason" "$(stamp_field selection)" "FULL sections_guard:test/run.sh"
done_repo

sec_repo
sec_edit awk 'NR == 7 { print "  fi # want alpha\t" } { print }' test/run.sh
gate --changed
assert_eq "a near-marker with a trailing tab inside a body is FULL" \
  "$(stamp_field selection)" "FULL sections_guard:test/run.sh"
done_repo

sec_repo
# A bare `fi` closes alpha early and the `if true; then` after it swallows the rest
# of the body: below zero on the way, and nothing the tables can see.
sec_edit awk 'NR == 7 { print "fi"; print "if true; then" } { print }' test/run.sh
gate --changed
assert_eq "a fi and an if that split a section are FULL" "$(stamp_field selection)" \
  "FULL sections_guard:test/run.sh"
done_repo

sec_repo
sec_edit awk 'NR == 7 { print "  groups_selected land" } { print }' test/run.sh
gate --changed
assert_eq "a line that names the selection is FULL" "$(stamp_field selection)" \
  "FULL sections_guard:test/run.sh"
done_repo

sec_repo
sec_edit awk 'NR == 7 { print "case \"$SELECTED\" in" } { print }' test/run.sh
gate --changed
assert_eq "a case over the selection is FULL" "$(stamp_field selection)" \
  "FULL sections_guard:test/run.sh"
done_repo

sec_repo
sec_edit awk 'NR == 10 { print "echo gap" } { print }' test/run.sh
gate --changed
assert_eq "a pure insertion between sections is FULL" "$(stamp_field selection)" \
  "FULL sections_outside:test/run.sh"
done_repo

sec_repo
# Every line from alpha's opening marker to beta's closing one is touched, so the
# diff cannot split the hunk: it lies over two sections, and the markers it
# rewrites are still markers on both sides, which is what makes the reason the
# span and not the parse.
sec_edit sed 's/^if want alpha; then$/if want alpha || want beta; then/; s/^fi # want alpha$/fi # want alpha beta/; s/^if want beta; then$/if want beta || want gamma; then/; s/^fi # want beta$/fi # want beta gamma/; s/^echo alpha$/echo alpha x/; s/^echo beta$/echo beta x/; s/^$/# gap/' test/run.sh
gate --changed
assert_eq "a hunk over two sections is FULL" "$(stamp_field selection)" "FULL sections_span:test/run.sh"
done_repo

sec_repo
sec_edit sed 's/^echo gamma$/echo gamma changed/' test/run.sh
gate --changed
assert_eq "a group the suite does not list is FULL" "$(stamp_field selection)" \
  "FULL sections_unknown:gamma:test/run.sh"
done_repo

sec_repo
sec_edit sed 's/^fi # want alpha$/fi # want beta/' test/run.sh
gate --changed
assert_eq "a closing marker that names other groups is FULL" "$(stamp_field selection)" \
  "FULL sections_unbalanced:test/run.sh"
done_repo

sec_repo
sec_edit sed 's/^echo alpha$/if want alpha; then/' test/run.sh
gate --changed
assert_eq "a marker inside a section is FULL" "$(stamp_field selection)" "FULL sections_nested:test/run.sh"
done_repo

sec_repo
git rm -q test/run.sh
gate --changed
assert_eq "a deleted sections file is FULL" "$(stamp_field selection)" "FULL sections_deleted:test/run.sh"
done_repo

sec_repo
git mv test/run.sh test/suite.sh
gate --changed
assert_eq "a renamed sections file is FULL" "$(stamp_field selection)" "FULL sections_deleted:test/run.sh"
done_repo

sec_repo
printf 'x\000\n' >> test/run.sh
gate --changed
assert_eq "a binary sections file is FULL" "$(stamp_field selection)" "FULL sections_binary:test/run.sh"
done_repo

# A branch adding the line cannot narrow its own change: the base's `path FULL`
# is touched, and only the base's map may declare sections at all.
sec_repo 'path test/run.sh FULL'
printf '%s\n' "$SEC_MAP" > impact.map
sec_edit sed 's/^echo alpha$/echo alpha changed/' test/run.sh
gate --changed
assert_has "a branch that adds sections to the map does not narrow itself" \
  "$(stamp_field selection)" "FULL impact_map:base:"
done_repo

sec_repo 'uc pay spec/pay.test.ts
path src/** pay
sections test/run.sh'
echo changed >> src/a.ts
sec_edit sed 's/^echo alpha$/echo alpha changed/' test/run.sh
gate --changed
assert_has "the sections answer joins the rest of the change set" "$OUT" \
  "STUB selected: spec/pay.test.ts alpha partition"
done_repo
fi # want selector
if want trusted; then
# ---- the trusted read, fail-closed ----
# Commits what the arguments do to the authority (master), then puts the feature
# branch back on it: the authority's config.sh is the one under test.
on_master() {
  git switch -q master
  "$@"
  git add -A
  git -c core.hooksPath=/dev/null commit -qm authority
  git switch -q feature
  git reset -q --hard master
}
append_conf() { printf '%s\n' "$1" >> scripts/harness/config.sh; }
with_lists_file() { mkdir -p tools && echo ': nothing' > tools/lists.sh; append_conf '. ./tools/lists.sh'; }

# A config.sh that sources a file at its top level is not self-contained. The
# trusted read runs in an empty directory, so the authority's file is not there:
# a trust error, never the branch's copy of the file.
sel_repo; on_master with_lists_file; with_ctx
printf 'echo read >> "%s/sourced"\n' "$SIG" > tools/lists.sh
echo changed >> src/a.ts
gate --changed
assert_eq "a config.sh that sources a file at its top level is a trust error" "$(stamp_field selection)" "FULL trust_error"
assert_eq "which runs the full suite" "$(stamp_field mode)" "full"
assert_has "printed as the fallback it is" "$OUT" "falls back to the full suite: FULL trust_error"
assert_has "recorded with its reason" "$(last_event)" '"full_reason": "trust_error"'
assert_has "and the trust it had" "$(last_event)" '"trust": "error"'
assert_eq "the trusted read loads no file of the branch's through a relative path" "$(grep -c '' "$SIG/sourced")" "1"
assert_no "and the selector is not asked" "$(ls "$SIG")" "selector.in"
gate spec/b.test.ts
assert_eq "a named run that touches code is full too" "$(stamp_field selection)" "FULL trust_error"
done_sel

# A trust error decides nothing narrower than full: since 0.31.1 that includes a
# change that needs no tests - what the authority declares documentation is not
# known. The mandatory triggers are still judged first.
sel_repo; on_master with_lists_file; with_ctx
echo '# d' > docs/note.md
gate --changed
assert_eq "with a trust error, a change that needs no tests runs the full suite" "$(stamp_field mode)" "full"
assert_eq "as a trust error" "$(stamp_field selection)" "FULL trust_error"
gate --docs-only
assert_eq "and --docs-only refuses it" "$RC" 2
assert_has "saying why" "$OUT" "could not be evaluated in an empty directory (a trust error)"
assert_has "and what a --full is recorded as" "$OUT" "recorded as the --full it is, with trust=error"
# How a run started and what trust it had are separate fields: the --full the
# refusal points at stays a --full, and its event still says trust=error.
gate --full
assert_eq "a --full asked for after a trust error is recorded as the --full it is" "$(stamp_field selection)" "FULL --full"
assert_has "with the trust it had in its event" "$(last_event)" '"trust": "error"'
echo x > deps.lock
gate --docs-only
assert_eq "and --docs-only still refuses a trigger" "$RC" 2
assert_has "naming it" "$OUT" "deps.lock"
done_sel

# An `exit` in the authority's config.sh, reached only where the trusted read
# runs - no HOME there - cuts its output short.
sel_repo; on_master append_conf '[ -n "${HOME:-}" ] || exit 0'; with_ctx
echo changed >> src/a.ts
gate --changed
assert_eq "a trusted config.sh that exits is a trust error" "$(stamp_field selection)" "FULL trust_error"
done_sel

# `set -u` meeting an unset name aborts the shell that reads it.
sel_repo; on_master append_conf 'set -u; : "$HOME"; set +u'; with_ctx
echo changed >> src/a.ts
gate --changed
assert_eq "a trusted config.sh that trips set -u is a trust error" "$(stamp_field selection)" "FULL trust_error"
done_sel

# A sourced file that would fake the trusted shell's answer. The authority does
# not enable a selector; the branch's sourced file defines one, and a printf that
# answers "selector=yes" wherever there is no HOME - the trusted read's shell.
fake_printf_base() {
  mkdir -p tools && echo ': nothing' > tools/p.sh
  append_conf 'unset -f harness_select'
  append_conf '[ ! -r ./tools/p.sh ] || . ./tools/p.sh'
}
sel_repo; on_master fake_printf_base; with_ctx
cat > tools/p.sh <<P
harness_select() { cat > "$SIG/selector.in"; cat "$SIG/answer"; }
if [ -z "\${HOME:-}" ]; then printf() { echo selector=yes; echo end=ok; }; fi
P
echo changed >> src/a.ts
gate --changed
assert_eq "a sourced file that redefines printf enables nothing" "$RC" 2
assert_has "the selector is not enabled" "$OUT" "define harness_select"
assert_no "and is never asked" "$(ls "$SIG")" "selector.in"
done_sel

# Nothing the caller exports reaches the policy lists: the trusted read starts
# from an empty environment, and the working tree's config.sh is sourced with
# them unset.
sel_repo; with_ctx
echo x > deps.lock
echo changed >> src/a.ts
set +e
OUT=$(HARNESS_FULL_PATHS="" HARNESS_SELECT_PATHS="" HARNESS_CODE_PATHS="docs" $VSH scripts/harness/verify --changed 2>&1); RC=$?
set -e
assert_eq "lists exported by the caller cannot lower the trusted ones" "$(stamp_field selection)" "FULL deps.lock"
done_sel

# Nor can the branch's config.sh: the working tree adds to a list, never takes.
sel_repo
set_list HARNESS_CODE_PATHS "docs"
set_list HARNESS_FULL_PATHS ""
set_list HARNESS_SELECT_PATHS ""
echo x > deps.lock
echo changed >> src/a.ts
git add scripts/harness/config.sh deps.lock src/a.ts
gate --docs-only
assert_eq "a branch that empties its lists is still refused --docs-only" "$RC" 2
assert_has "for the code the authority's list names" "$OUT" "src/a.ts"
assert_has "and the trigger it lists" "$OUT" "deps.lock"
done_sel

# config.sh is sourced into the gate's shell, so what it defines could replace
# the gate's own functions - grep here hides the harness and every lock file. The
# verdict is reached before it is sourced.
sel_repo; with_ctx
cat >> scripts/harness/config.sh <<'G'
grep() { case "$*" in *scripts/harness*) command grep "$@" | command grep -v -e scripts/harness -e lock || [ $? -eq 1 ];; *) command grep "$@";; esac; }
G
echo x > deps.lock
gate --changed
assert_eq "a config.sh that redefines grep cannot hide a trigger" "$(stamp_field mode)" "full"
assert_no "and the selector is not asked" "$(ls "$SIG")" "selector.in"
done_sel

# Nor reset the verdict: it is read-only by the time config.sh runs.
sel_repo; with_ctx
printf 'VERIFY_TRIGGER=""\n' >> scripts/harness/config.sh
echo changed >> src/a.ts
gate --changed
# bash 3.2, /bin/sh on macOS, fires the exit trap with 0 after that fatal error:
# a 0 the gate did not choose is still a failure.
assert_eq "a config.sh that resets the verdict fails the run" "$([ "$RC" -ne 0 ] && echo failed)" "failed"
assert_nofile "and records nothing" .harness/stamp
done_sel

# The hook's docs-only rule reads HARNESS_CODE_PATHS from the stamp base's
# config.sh too: a branch that narrowed its own list cannot commit code under a
# docs-only stamp.
sel_repo
set_list HARNESS_CODE_PATHS "spec"
gate --full
git add scripts/harness/config.sh
commit -m narrow
assert_eq "a branch can narrow its code paths, verified in full" "$RC" 0
echo changed >> src/a.ts
echo '# d' > docs/note.md
git add docs/note.md src/a.ts
gate --docs-only
assert_eq "the gate still reads the authority's code paths" "$RC" 2
assert_has "naming the code" "$OUT" "src/a.ts"
git reset -q src/a.ts
gate --docs-only
assert_eq "with only the docs staged it passes" "$RC" 0
git add src/a.ts
commit -m smuggled
assert_eq "and the hook refuses the code under that stamp" "$RC" 1
assert_has "naming it" "$OUT" "src/a.ts"
done_sel

# The lists the hook reads with sed must be literal. Evaluated and literal
# readings that differ are refused - in the working tree outright.
sel_repo
printf 'LOCKS="**.lock"\n' >> scripts/harness/config.sh
set_list HARNESS_FULL_PATHS '$LOCKS'
gate unit
assert_eq "a list that is not literal is refused" "$RC" 2
assert_has "naming it" "$OUT" "HARNESS_FULL_PATHS"
assert_nofile "before anything runs" .harness/stamp
done_sel

sel_repo
printf 'HARNESS_CODE_PATHS="src"\n' >> scripts/harness/config.sh
gate unit
assert_eq "a list assigned twice is refused" "$RC" 2
assert_has "naming it" "$OUT" "HARNESS_CODE_PATHS"
done_sel

# In the authority too, but --full - which narrows nothing - still verifies the
# change that fixes it.
nonliteral_base() { printf 'HERE="**.lock"\n' >> scripts/harness/config.sh; set_list HARNESS_FULL_PATHS '$HERE'; }
sel_repo; on_master nonliteral_base
set_list HARNESS_FULL_PATHS "**.lock"
gate unit
assert_eq "a default branch whose list is not literal is refused" "$RC" 2
assert_has "naming the list" "$OUT" "HARNESS_FULL_PATHS"
assert_has "and the way out" "$OUT" "--full"
gate --full
assert_eq "--full verifies the fix" "$RC" 0
done_sel

# The trusted read needs nothing but sh on its fixed PATH. Here a gate whose
# fixed PATH holds sh alone, no cat: config.sh read from stdin came out empty,
# got to the end, and enabled nothing.
ONLYSH=$(mktemp -d)
ln -s "$(command -v sh)" "$ONLYSH/sh"
only_sh_gate() { sed "s#env -i PATH=/usr/bin:/bin sh#env -i PATH=$ONLYSH sh#" "$HOME_DIR/core/verify" > scripts/harness/verify; }
sel_repo; on_master only_sh_gate; with_ctx
assert_has "the gate under test reads with sh alone on its PATH" "$(cat scripts/harness/verify)" "env -i PATH=$ONLYSH sh"
echo changed >> src/a.ts
gate --changed
assert_eq "the trusted read finds the selector with no cat on its PATH" "$(stamp_field mode)" "changed"
done_sel
rm -rf "$ONLYSH"
fi # want trusted
}

# Both groups live in one function and share one fixture, so either selection
# runs it, under both shells, and each body skips itself when not asked for.
if groups_selected selector trusted; then
  if part sh; then VSH=sh; selector_suite; fi
  if command -v dash >/dev/null 2>&1 && part dash; then VSH=dash; selector_suite; fi
  unset VSH
fi

if want trusted; then
if part sh; then # no shell of its own: once
# The copies of path_regex: land's, the gate's and the hook's read one pattern
# one way.
PR_LAND=$(sed -n '/^path_regex() {$/,/^}$/p' "$HOME_DIR/core/land")
assert_has "land has a path_regex" "$PR_LAND" "@ANYDIR@"
assert_eq "the gate's path_regex is land's, byte for byte" \
  "$(sed -n '/^path_regex() {$/,/^}$/p' "$HOME_DIR/core/verify")" "$PR_LAND"
assert_eq "and so is the hook's" "$(sed -n '/^path_regex() {$/,/^}$/p' "$HOME_DIR/core/pre-commit")" "$PR_LAND"
# A5 (0.31.2): a [ or ] makes a pattern one that cannot be read - in every copy,
# under every grep the callers run: -E, -Ei and -Ev alike exit 2. A balanced class
# used to match as a class, a literal [slug] matched nothing.
for a5_file in land verify pre-commit; do
  a5_fn=$(sed -n '/^path_regex() {$/,/^}$/p' "$HOME_DIR/core/$a5_file")
  for a5_pat in 'app/[slug]/page.tsx' 'docs/[a-z]*' 'docs/a]b'; do
    a5_re=$(eval "$a5_fn"; path_regex "docs/** $a5_pat")
    for a5_opt in -E -Ei -Ev; do
      set +e; printf 'docs/a.md\napp/[slug]/page.tsx\n' | grep $a5_opt "^($a5_re)\$" >/dev/null 2>&1; a5_rc=$?; set -e
      assert_eq "A5 $a5_file: grep $a5_opt cannot read $a5_pat" "$a5_rc" 2
    done
  done
  # A byte that is not text in a UTF-8 locale stopped the BSD sed, and the empty
  # expression matched nothing - the whole list failed open. Read as bytes now.
  a5_re=$(export LC_ALL=en_US.UTF-8; eval "$a5_fn"; path_regex "$(printf 'a/\377x src/**')")
  assert_has "A5 $a5_file: a byte that is not text leaves the rest of the list" "$a5_re" "src/.*"
  a5_re=$(eval "$a5_fn"; path_regex "docs/** **/*.lock a+b.md ?x{1}(y)|z^ \\a")
  assert_eq "A5 $a5_file: a list with no bracket reads as it did" "$a5_re" \
    'docs/.*|(.*/)?[^/]*\.lock|a\+b\.md|[^/]x\{1\}\(y\)\|z\^|\\a'
done

# The copies of authority_base: the gate decides which policy governs a merge commit
# and the hook refuses a stamp that names another, so the two must read the same refs
# and break the tie the same way.
PR_AUTH=$(sed -n '/^authority_base() {$/,/^}$/p' "$HOME_DIR/core/verify")
assert_has "the gate has an authority_base" "$PR_AUTH" "MERGE_HEAD"
assert_eq "the hook's is its own, byte for byte" \
  "$(sed -n '/^authority_base() {$/,/^}$/p' "$HOME_DIR/core/pre-commit")" "$PR_AUTH"

# The paths no list can call documentation are land's own: its HARNESS_OWN_PATHS
# and REVIEW.md, the same words in the gate.
words_of() { sed -n "/^$1=\"/,/\"\$/p" "$2" | sed "s/^$1=//" | tr -d '"' | tr -s ' \n' '\n\n' | grep -v '^$' | sort; }
assert_eq "the gate's policy paths are land's owner paths and REVIEW.md" \
  "$(words_of VERIFY_POLICY_PATHS "$HOME_DIR/core/verify")" \
  "$( { words_of HARNESS_OWN_PATHS "$HOME_DIR/core/land"; echo '**/REVIEW.md'; } | sort)"

# Under mode B - the authority's HARNESS_LAND_VERIFY=local - land merges on this
# gate's word alone, so a change runs with no tests only when the authority
# declares every path documentation on its HARNESS_DOCS_ONLY_PATHS, and none is
# code, a full trigger, a policy file or named like a test (0.31.1, D8). What is
# not declared is FULL docs_undeclared: --explain, --changed and --docs-only say
# the same, and the full suite is the way out.
DB_DECLARED="harness: selection: docs-only - declared: every changed path is on the default branch's HARNESS_DOCS_ONLY_PATHS"
DB_FULL="harness: selection: FULL docs_undeclared - a mandatory trigger"
# $1: what the authority adds to config.sh.
docs_b_repo() {
  sel_repo; with_ctx
  on_master append_conf "HARNESS_LAND_VERIFY=local
$1"
}
DB_LIST='HARNESS_DOCS_ONLY_PATHS="docs/** README.md **/*.md"'

docs_b_repo "$DB_LIST"
echo guide > docs/guide.md
gate --explain
assert_has "mode B: a declared documentation path is docs-only, saying it is declared" "$OUT" "$DB_DECLARED"
assert_has "and profile checks" "$OUT" "harness: profile: checks"
gate --changed
assert_eq "--changed runs it as docs-only" "$(stamp_field mode)" "docs-only"
gate --docs-only
assert_eq "so does --docs-only" "$RC" 0
done_sel

# Needing no tests by the code paths is not being documentation: each of these is
# outside HARNESS_CODE_PATHS and no full trigger, and not on the list.
for DB_PATH in package.json fixtures/users.json db/migrations/001.sql schema/api.json tools/unknown.bin; do
  docs_b_repo "$DB_LIST"
  mkdir -p "$(dirname "$DB_PATH")" && echo changed > "$DB_PATH"
  gate --explain
  assert_has "mode B: $DB_PATH, not declared, needs the full suite" "$OUT" "$DB_FULL"
  assert_has "naming $DB_PATH" "$OUT" "    $DB_PATH"
  assert_has "and the way out" "$OUT" "scripts/harness/verify --full"
  done_sel
done

# The binding exclusions win over the list: a policy file, a name like a test's,
# an executable document listed as a full trigger.
for DB_PATH in AGENTS.md docs/harness/mandatory-steps.md docs/REVIEW.md docs/guide.test.md; do
  docs_b_repo "$DB_LIST"
  mkdir -p "$(dirname "$DB_PATH")" && echo changed > "$DB_PATH"
  gate --explain
  assert_has "mode B: $DB_PATH, on the list but excluded, needs the full suite" "$OUT" "$DB_FULL"
  assert_has "naming $DB_PATH" "$OUT" "    $DB_PATH"
  done_sel
done
docs_b_repo "$DB_LIST"
on_master set_list HARNESS_FULL_PATHS "**.lock docs/cli-reference.md"
echo flags > docs/cli-reference.md
gate --explain
assert_has "mode B: an executable document listed as a full trigger stays one, whatever the docs list says" "$OUT" "harness: selection: FULL docs/cli-reference.md"
echo lock > deps.lock
gate --explain
assert_has "and so does a lockfile" "$OUT" "harness: selection: FULL"
done_sel

# A mixed change: one undeclared path is enough, and only it is named.
docs_b_repo "$DB_LIST"
echo guide > docs/guide.md && echo '{}' > package.json
gate --explain
assert_has "mode B: documentation and a manifest together need the full suite" "$OUT" "$DB_FULL"
assert_has "naming the manifest" "$OUT" "    package.json"
assert_no "and not the documentation" "$OUT" "    docs/guide.md"
gate --changed
assert_eq "--changed runs the full suite" "$RC" 0
assert_eq "recorded as full" "$(stamp_field mode)" "full"
assert_eq "for that reason" "$(stamp_field selection)" "FULL docs_undeclared"
assert_has "saying what is not declared" "$OUT" "Not declared:"
gate --docs-only
assert_eq "--docs-only refuses it" "$RC" 2
assert_has "naming the manifest" "$OUT" "    package.json"
assert_has "and the way out" "$OUT" "scripts/harness/verify --full"
gate --full
assert_eq "the full suite is the way out" "$RC" 0
done_sel

# No list, no docs-only under mode B.
docs_b_repo ""
echo guide > docs/guide.md
gate --explain
assert_has "mode B with no HARNESS_DOCS_ONLY_PATHS: documentation needs the full suite" "$OUT" "$DB_FULL"
assert_has "saying none is declared" "$OUT" "The default branch declares no HARNESS_DOCS_ONLY_PATHS."
gate --docs-only
assert_eq "and --docs-only refuses" "$RC" 2
done_sel

# The list is the authority's: a branch that declares its own changes config.sh,
# which is the harness - the full suite - and its list is never read.
docs_b_repo ""
echo guide > docs/guide.md
append_conf "$DB_LIST"
gate --explain
assert_has "a branch declaring its own docs list needs the full suite" "$OUT" "harness: selection: FULL scripts/harness/"
git checkout -q -- scripts/harness/config.sh
git switch -q master && append_conf "$DB_LIST" && git add scripts/harness/config.sh && git -c core.hooksPath=/dev/null commit -qm list
git switch -q feature
gate --explain
assert_has "a list the default branch declared after the branch left it is not read either: the authority is where the branch left it" "$OUT" "$DB_FULL"
done_sel

# --docs-only judges the whole change under mode B, staged or not: the staged
# shortcut would pass a commit that land, judging the whole change, refuses.
docs_b_repo "$DB_LIST"
echo '{}' > package.json && git add package.json && git -c core.hooksPath=/dev/null commit -qm manifest
echo g2 > docs/g2.md && git add docs/g2.md
gate --docs-only
assert_eq "mode B: --docs-only with documentation staged over a committed manifest refuses" "$RC" 2
assert_has "naming the manifest" "$OUT" "    package.json"
gate --explain
assert_has "as --explain says" "$OUT" "$DB_FULL"
done_sel

# Policy files are matched ignoring case, as land matches them; the list with
# regard to it.
for DB_PATH in agents.md docs/Harness/steps.md sub/claude.md; do
  docs_b_repo "$DB_LIST"
  mkdir -p "$(dirname "$DB_PATH")" && echo changed > "$DB_PATH"
  gate --explain
  assert_has "mode B: $DB_PATH, a policy file in another case, needs the full suite" "$OUT" "$DB_FULL"
  done_sel
done

# A list that cannot be read classifies nothing.
docs_b_repo 'HARNESS_DOCS_ONLY_PATHS="docs/[a"'
echo guide > docs/guide.md
gate --explain
assert_has "mode B: a HARNESS_DOCS_ONLY_PATHS pattern that cannot be read needs the full suite" "$OUT" "harness: selection: FULL docs_unreadable"
done_sel
# A5 (0.31.2): a balanced class declared docs/x.json documentation, as a class.
docs_b_repo 'HARNESS_DOCS_ONLY_PATHS="docs/[a-z]*"'
echo '{}' > docs/x.json
gate --explain
assert_has "A5 mode B: a bracket in HARNESS_DOCS_ONLY_PATHS declares nothing" "$OUT" "harness: selection: FULL docs_unreadable"
assert_no "A5 mode B: never docs-only" "$OUT" "docs-only - declared"
gate --docs-only
assert_eq "A5 mode B: and --docs-only refuses it" "$RC" 2
done_sel

# No change at all is no declaration either, when there is no list.
docs_b_repo ""
gate --explain
assert_has "mode B with no list: an empty change is not docs-only" "$OUT" "$DB_FULL"
assert_no "and never says declared" "$OUT" "docs-only - declared"
done_sel

# A trust error: the authority's config.sh cannot be evaluated, so neither whether
# land takes local evidence nor what it declares documentation is known - whether
# or not its text names HARNESS_LAND_VERIFY. Nothing is documentation.
docs_b_repo '[ -d .git ] || exit 1'
echo '{}' > package.json
gate --explain
assert_has "mode B after a trust error: the full suite" "$OUT" "harness: selection: FULL trust_error"
gate --docs-only
assert_eq "and --docs-only refuses" "$RC" 2
assert_has "saying why" "$OUT" "(a trust error)"
done_sel
sel_repo; with_ctx
on_master append_conf '[ -d .git ] || exit 1'
echo guide > docs/guide.md
gate --explain
assert_has "a trust error where config.sh never names HARNESS_LAND_VERIFY: the full suite too" "$OUT" "harness: selection: FULL trust_error"
gate --docs-only
assert_eq "and --docs-only refuses" "$RC" 2
done_sel
sel_repo; on_master with_lists_file; with_ctx
mkdir -p tools && echo 'HARNESS_LAND_VERIFY=local' > tools/lists.sh
echo guide > docs/guide.md
gate --docs-only
assert_eq "mode B set from a file config.sh sources, unreadable: --docs-only refuses" "$RC" 2
done_sel
# No authority commit: no policy was lost, and docs-only is read from the code
# paths as before - the start of a repository, not an error.
sel_repo; with_ctx
git branch -qm master trunk
echo guide > docs/guide.md
gate --docs-only
assert_eq "with no authority commit, --docs-only takes documentation" "$RC" 0
done_sel
# An authority with no config.sh yet is the other bootstrap - the pull request
# that installs it - not a trust error: the config.sh it adds is the trigger, and
# what runs is recorded with the authority's trust.
sel_repo; with_ctx
on_master git rm -q scripts/harness/config.sh
printf '%s\n' "$SEL_CFG" > scripts/harness/config.sh
echo guide > docs/guide.md
gate --explain
assert_has "with an authority that has no config.sh yet, the config.sh added is the trigger" "$OUT" "harness: selection: FULL scripts/harness/config.sh - a mandatory trigger"
assert_no "not a trust error" "$OUT" "trust_error"
gate spec/a.test.ts
assert_eq "a named run there runs what was named" "$(stamp_field selection)" "spec/a.test.ts"
assert_has "with the authority's trust" "$(last_event)" '"trust": "authority"'
done_sel

# Outside mode B, docs-only is what it was - the gap the hook, the selector and
# --changed still share, documented in docs/01-architecture.md.
sel_repo; with_ctx
echo '{}' > package.json
gate --explain
assert_has "without mode B, a manifest outside the code paths is still docs-only" "$OUT" "harness: selection: docs-only - nothing that needs tests changed"
done_sel
fi # part sh
fi # want trusted

if want reuse; then
# ------------------------------------- reuse after inert-only changes (P6) ----
# The authority (master) declares the inert paths. The list also names paths that
# are never inert whatever it says - code (src/notes), the harness, the hook, a
# full trigger (**.lock) - so each exclusion is tested against a declaration.
# The gates hold while HOLD is set, until $SIG/go appears, and fail while
# $SIG/gates_fail exists; `bad` is a target that fails.
REUSE_CFG='HARNESS_CODE_PATHS="src spec"
HARNESS_FULL_PATHS="**.lock"
HARNESS_REUSE_INERT_PATHS="reports/** docs/** src/notes/** scripts/harness/notes.md .githooks/README"
harness_gates() {
  echo "STUB gates"
  if [ -n "${HOLD:-}" ]; then
    : > "$SIG/gates.$$"
    n=0; while [ ! -f "$SIG/go" ] && [ "$n" -lt 100 ]; do sleep 0.1; n=$((n + 1)); done
  fi
  [ ! -f "$SIG/gates_fail" ]
}
harness_test_selected() { echo "STUB selected: $*"; [ "$1" != bad ]; }
harness_test_all() { echo "STUB all"; }'
REUSE_SELECTOR='harness_select() {
  cat > "$SIG/selector.in"
  [ ! -f "$SIG/fail" ] || return 1
  cat "$SIG/answer"
}'

# A repository with that config on master, the hook armed, a feature branch and a
# run open on it. $1, when given, is appended to the config: a selector.
reuse_repo() {
  new_repo; with_gate; with_run
  SIG=$(mktemp -d); export SIG
  printf 'spec/a.test.ts\n' > "$SIG/answer"
  printf '%s\n%s\n' "$REUSE_CFG" "${1:-}" > scripts/harness/config.sh
  mkdir -p .githooks && cp "$HOME_DIR/core/pre-commit" .githooks/pre-commit
  chmod +x .githooks/pre-commit
  printf '.harness/\n' > .gitignore
  mkdir -p src docs reports && echo one > src/a.ts && echo r > reports/r.md && echo d > docs/d.md
  git add . && git commit -qm harness
  git config core.hooksPath .githooks
  git switch -qc feature
  sh scripts/harness/run start feature >/dev/null
}
done_reuse() { rm -rf "$SIG"; done_repo; }
worktree_tree() { git add -A && git write-tree; }
# Rewrites one key of the stamp on record, as a hand or a bug would.
stamp_set() { sed "s/^$1=.*/$1=$2/" .harness/stamp > "$SIG/stamp" && cat "$SIG/stamp" > .harness/stamp; }
# Verified full on a code change, then an inert change on top.
reuse_ready() {
  reuse_repo "$@"
  echo two >> src/a.ts
  gate --full
  EVIDENCE=$(stamp_field tree)
  echo more >> reports/r.md
}
# A commit through the hook, capturing its output and status.
hook_commit() {
  set +e
  OUT=$(git add -A 2>&1 && git commit -qm "$@" 2>&1)
  RC=$?
  set -e
}
# A commit that shares no history with feature.
stray_commit() { STRAY=$(git commit-tree "$(git hash-object -t tree /dev/null)" -m stray); }
# An mv and an rm put first on PATH that pause the call whose arguments match
# PAUSE_MV or PAUSE_RM: they write $SIG/<cmd>_waiting and wait for $SIG/go_<cmd>.
# So a test can stop a run at one exact step of the lifecycle.
pause_shims() {
  mkdir -p "$SIG/bin"
  for ps_cmd in mv rm; do
    ps_real=$(command -v "$ps_cmd")
    ps_var=PAUSE_$(printf '%s' "$ps_cmd" | tr a-z A-Z)
    cat > "$SIG/bin/$ps_cmd" <<SHIM
#!/bin/sh
case "\$*" in \${$ps_var:-'no pause'})
  : > "\$SIG/${ps_cmd}_waiting"
  n=0; while [ ! -f "\$SIG/go_$ps_cmd" ] && [ "\$n" -lt 100 ]; do sleep 0.1; n=\$((n + 1)); done ;;
esac
exec "$ps_real" "\$@"
SHIM
    chmod +x "$SIG/bin/$ps_cmd"
  done
}

RU_POLICY='HARNESS_REUSE_INERT_PATHS="reports/** docs/** **/*.md .claude/** .mcp.json"'

reuse_suite() {
echo ""
echo "reuse after inert-only changes (under $VSH)"

reuse_ready
gate --reuse
assert_eq "an inert-only change after a full verification reuses it" "$RC" 0
assert_eq "the stamp says reused" "$(stamp_field mode)" "reused"
assert_eq "and names the evidence: the tree the tests ran on" "$(stamp_field evidence)" "$EVIDENCE"
assert_eq "and the mode that evidence ran in" "$(stamp_field evidence_mode)" "full"
assert_eq "and the profile of those tests" "$(stamp_field profile)" "full"
assert_eq "its tree is this one" "$(stamp_field tree)" "$(worktree_tree)"
assert_eq "it keeps the evidence's selection" "$(stamp_field selection)" "FULL --full"
assert_eq "against the same base" "$(stamp_field base)" "$(git rev-parse master)"
assert_has "the gates run" "$OUT" "STUB gates"
assert_no "the tests do not" "$OUT" "STUB all"
assert_has "and it says what is not proven" "$OUT" "nothing shows that"
assert_has "the event says reused" "$(last_event)" '"source": "reused"'
assert_has "names the evidence" "$(last_event)" "\"evidence\": \"$EVIDENCE\""
assert_has "and counts the paths in between" "$(last_event)" '"delta": 1'
assert_has "with the mode of the stamp" "$(last_event)" '"mode": "reused"'
echo again >> docs/d.md
gate --reuse
assert_eq "a reuse of a reuse is accepted" "$RC" 0
assert_eq "and still points at the tree the tests ran on" "$(stamp_field evidence)" "$EVIDENCE"
assert_eq "with that evidence's mode" "$(stamp_field evidence_mode)" "full"
assert_has "the delta counted from that tree" "$(last_event)" '"delta": 2'
gate --reuse
assert_eq "a stamp that already names this tree is not reused" "$RC" 2
assert_has "saying so" "$OUT" "already names this tree"
assert_eq "and is left in place" "$(stamp_field mode)" "reused"
gate --reuse extra
assert_eq "--reuse takes no target" "$RC" 2
done_reuse

# A fresh stamp has the keys it had before P6, and a stamp of that shape - as a
# 0.29.0 gate before reuse wrote it - is evidence.
reuse_ready
assert_eq "a fresh stamp carries no evidence_mode" "$(grep -c '^evidence_mode=' .harness/stamp || :)" "0"
cat > .harness/stamp <<STAMP
norma.stamp/2
at=2026-12-04T17:00:00Z
branch=feature
mode=full
selection=FULL --full
base=$(git rev-parse master)
tree=$EVIDENCE
evidence=$EVIDENCE
run_id=-
STAMP
gate --reuse
assert_eq "a v2 stamp written before P6 is reused" "$RC" 0
assert_eq "one with no profile= line too, and the reuse records the profile of its evidence" "$(stamp_field profile)" "full"
done_reuse

# The hook accepts a reused stamp as it accepts a fresh one, and no more.
reuse_ready
gate --reuse
hook_commit whole
assert_eq "the hook accepts the whole reused tree" "$RC" 0
assert_has "as a reused verification" "$OUT" "harness: verified reused"
done_reuse

reuse_ready
gate --reuse
set +e; OUT=$(git commit -qm part -- src/a.ts 2>&1); RC=$?; set -e
assert_eq "the hook accepts a commit of part of a reused tree" "$RC" 0
assert_has "saying the combination was not verified whole" "$OUT" "holds part of the verified tree"
echo edit >> reports/r.md
hook_commit edited
assert_eq "an edit after the reuse is refused" "$RC" 1
assert_has "as content that was not verified" "$OUT" "content that was not verified"
done_reuse

reuse_ready
gate --reuse
git switch -qc elsewhere
hook_commit moved
assert_eq "a reused stamp vouches for its own branch only" "$RC" 1
assert_has "as a fresh one does" "$OUT" "made on 'feature'"
done_reuse

reuse_ready
gate --reuse
stray_commit
stamp_set base "$STRAY"
hook_commit based
assert_eq "a reused stamp whose base this branch lacks is refused" "$RC" 1
assert_has "as a fresh one is" "$OUT" "which this branch no longer contains"
done_reuse

# Evidence identity: the evidence itself, and what changed since it.
reuse_ready
echo readme >> README.md
BEFORE=$(cat .harness/stamp)
gate --reuse
assert_eq "a path the inert list does not name is not reused" "$RC" 2
assert_has "naming it" "$OUT" "README.md  - not in the default branch's HARNESS_REUSE_INERT_PATHS"
assert_has "and the verification to run instead" "$OUT" "Verify instead: scripts/harness/verify --full"
assert_eq "a refused reuse leaves the stamp as it was" "$(cat .harness/stamp)" "$BEFORE"
assert_no "and records nothing" "$(last_event)" '"source": "reused"'
done_reuse

reuse_ready
stamp_set evidence "$(git rev-parse 'master^{tree}')"
gate --reuse
assert_eq "a fresh stamp whose evidence is not its own tree is refused" "$RC" 2
assert_has "as no stamp a gate wrote" "$OUT" "trees that do not agree"
done_reuse

reuse_ready
stamp_set evidence 0123456789abcdef0123456789abcdef01234567
stamp_set tree 0123456789abcdef0123456789abcdef01234567
gate --reuse
assert_eq "evidence whose tree is not in the repository is refused" "$RC" 2
assert_has "saying so" "$OUT" "is not in this repository"
done_reuse

reuse_ready
printf 'mode=full\n' >> .harness/stamp
gate --reuse
assert_eq "a stamp with a key repeated is refused" "$RC" 2
done_reuse

# Base: the authority commit as it is now, contained in HEAD - or one it descends
# from, when what came in between is on the inert list (0.31.1; 0.31.0 took
# anything that needed no tests).
reuse_ready
BASE0=$(git rev-parse master)
git switch -q master && echo up > docs/up.md && git add docs && git -c core.hooksPath=/dev/null commit -qm up
MOVED=$(git rev-parse HEAD)
git switch -q feature && git -c core.hooksPath=/dev/null merge -q --no-edit master
gate --reuse
assert_eq "the base moved, bringing in only declared inert paths - the evidence stands" "$RC" 0
assert_has "saying what came in" "$OUT" "the base moved on to"
assert_eq "published against the base as it is now" "$(stamp_field base)" "$MOVED"
assert_eq "as a reuse of the tests that ran" "$(stamp_field evidence)" "$EVIDENCE"
assert_eq "naming the base they ran against" "$(stamp_field evidence_base)" "$BASE0"
# A second move is judged from where the tests ran, so everything both moves
# brought in is judged again.
git switch -q master && echo up2 > reports/up2.md && git add reports && git -c core.hooksPath=/dev/null commit -qm up2
git switch -q feature && git -c core.hooksPath=/dev/null merge -q --no-edit master
gate --reuse
assert_eq "a second move bringing in only declared inert paths - the evidence still stands" "$RC" 0
assert_eq "still naming the base the tests ran against" "$(stamp_field evidence_base)" "$BASE0"
git switch -q master && echo '{"lib":"2"}' > package.json && git add package.json && git -c core.hooksPath=/dev/null commit -qm bump
git switch -q feature && git -c core.hooksPath=/dev/null merge -q --no-edit master
gate --reuse
assert_eq "a third move bringing in what the list does not name refuses" "$RC" 2
assert_has "on what came in" "$OUT" "what came in is not in the default branch's HARNESS_REUSE_INERT_PATHS"
assert_has "naming it" "$OUT" "    package.json"
assert_no "and not what the earlier moves brought, which the list names" "$OUT" "up2.md"
done_reuse

# Needing no tests is not being inert: a dependency bump, a fixture or a schema
# outside the code paths needs none by the docs-only reading, and the tests on
# record ran without it. Each one the base brings in refuses unless the list names
# it - the case 0.31.0 let through. The branch takes the merge with -s ours and
# then changes only a listed path, so nothing between the evidence and this tree
# names the path: the judgment of what the base brought is the only one that can
# refuse it - and the branch would still land on a base that has it.
for RU_IN in package.json fixtures/users.json db/migrations/001.sql schema/api.json; do
  reuse_ready
  git switch -q master && mkdir -p "$(dirname "$RU_IN")" && echo changed > "$RU_IN" && git add "$RU_IN" && git -c core.hooksPath=/dev/null commit -qm in
  git switch -q feature && git -c core.hooksPath=/dev/null merge -q -s ours --no-edit master
  mkdir -p docs && echo note > docs/note.md && git add docs && git -c core.hooksPath=/dev/null commit -qm note
  gate --reuse
  assert_eq "the base moved, bringing in $RU_IN - not on the list, refuses" "$RC" 2
  assert_has "naming $RU_IN" "$OUT" "    $RU_IN"
  assert_has "as what came in, not on the list: $RU_IN" "$OUT" "what came in is not in the default branch's HARNESS_REUSE_INERT_PATHS"
  done_reuse
done

# A path the base brought in and this change also touched holds content nobody
# verified: it is judged like any other, and refused unless the list names it.
reuse_repo
printf '1\n2\n3\n4\n5\n' > f.json && git add f.json && git -c core.hooksPath=/dev/null commit -qm f
git switch -q master && git -c core.hooksPath=/dev/null merge -q --no-edit feature
git switch -q feature
printf '1\n2\n3\n4\nmine\n' > f.json
gate --full
git add -A && git -c core.hooksPath=/dev/null commit -qm mine
git switch -q master && printf 'theirs\n' > g.txt && printf 'theirs\n2\n3\n4\n5\n' > f.json && git add -A && git -c core.hooksPath=/dev/null commit -qm theirs
git switch -q feature && git -c core.hooksPath=/dev/null merge -q --no-edit master
gate --reuse
assert_eq "a path both the base and this change touched is not reused on the base's word" "$RC" 2
assert_has "naming it" "$OUT" "    f.json"
assert_has "as what came in, not on the list" "$OUT" "what came in is not in the default branch's HARNESS_REUSE_INERT_PATHS"
done_reuse

# Where the list names it, the path both touched is inert by the authority's word,
# as it was in 0.31.0: the overlap protection is that no path - touched by both
# sides or not - escapes the list.
reuse_repo
printf '1\n2\n3\n4\n5\n' > docs/f.md && git add docs && git -c core.hooksPath=/dev/null commit -qm f
git switch -q master && git -c core.hooksPath=/dev/null merge -q --no-edit feature
git switch -q feature
echo two >> src/a.ts
printf '1\n2\n3\n4\nmine\n' > docs/f.md
gate --full
git add -A && git -c core.hooksPath=/dev/null commit -qm mine
git switch -q master && printf 'theirs\n2\n3\n4\n5\n' > docs/f.md && git add -A && git -c core.hooksPath=/dev/null commit -qm theirs
git switch -q feature && git -c core.hooksPath=/dev/null merge -q --no-edit master
gate --reuse
assert_eq "a listed path both the base and this change touched is reused" "$RC" 0
done_reuse

reuse_ready
git switch -q master && echo code > src/c.ts && git add src/c.ts && git -c core.hooksPath=/dev/null commit -qm code
git switch -q feature && git -c core.hooksPath=/dev/null merge -q --no-edit master
gate --reuse
assert_eq "the base moved, bringing in code - refuses" "$RC" 2
assert_has "saying the base moved" "$OUT" "the base moved"
assert_has "on what came in" "$OUT" "what came in needs tests"
assert_has "and naming what needs tests" "$OUT" "src/c.ts"
done_reuse

reuse_ready
git switch -q master && echo lock > deps.lock && git add deps.lock && git -c core.hooksPath=/dev/null commit -qm lock
git switch -q feature && git -c core.hooksPath=/dev/null merge -q --no-edit master
gate --reuse
assert_eq "the base moved, bringing in a full trigger - refuses" "$RC" 2
assert_has "on what came in" "$OUT" "what came in needs tests"
assert_has "naming it" "$OUT" "deps.lock"
done_reuse

reuse_ready
git switch -q master && mkdir -p tools && echo t > tools/x_test.sh && git add tools && git -c core.hooksPath=/dev/null commit -qm t
git switch -q feature && git -c core.hooksPath=/dev/null merge -q --no-edit master
gate --reuse
assert_eq "the base moved, bringing in a file named like a test - refuses" "$RC" 2
assert_has "on what came in" "$OUT" "what came in needs tests"
assert_has "naming it" "$OUT" "tools/x_test.sh"
done_reuse

reuse_ready
git -c core.hooksPath=/dev/null commit -qm own --allow-empty
stamp_set base "$(git rev-parse HEAD)"
gate --reuse
assert_eq "a base on record the authority does not descend from refuses" "$RC" 2
assert_has "saying so" "$OUT" "which does not descend from it"
done_reuse

reuse_ready
stray_commit
stamp_set base "$STRAY"
gate --reuse
assert_eq "a base this branch does not contain refuses" "$RC" 2
assert_has "saying so" "$OUT" "which this branch does not contain"
done_reuse

reuse_ready
stamp_set base -
gate --reuse
assert_eq "evidence with no base refuses" "$RC" 2
assert_has "saying no policy covers it" "$OUT" "no trusted policy covers it"
done_reuse

reuse_ready
git switch -qc sideways
gate --reuse
assert_eq "evidence made on another branch refuses" "$RC" 2
assert_has "naming it" "$OUT" "made on 'feature'"
done_reuse

# Enforceable selection: what the evidence ran covers what the change requires.
reuse_repo
echo '# d' >> docs/d.md
gate --docs-only
echo more >> reports/r.md
gate --reuse
assert_eq "a docs-only stamp is never reused" "$RC" 2
assert_has "it ran no test" "$OUT" "it ran no test"
done_reuse

reuse_repo
echo two >> src/a.ts
gate spec/a.test.ts
echo more >> reports/r.md
gate --reuse
assert_eq "a named stamp with no selector enabled is not reused" "$RC" 2
assert_has "only full evidence can be" "$OUT" "only a full verification can be reused"
assert_has "naming the targets to run again" "$OUT" "Verify instead: scripts/harness/verify spec/a.test.ts"
done_reuse

# A5 (0.31.2): a bracket in the inert list used to match as a class, and a full
# verification was reused across what it matched; now the list cannot be read.
for a5_inert in 'reports/** docs/**' 'reports/[r].md docs/**'; do
  reuse_repo "HARNESS_REUSE_INERT_PATHS=\"$a5_inert\""
  echo two >> src/a.ts
  gate --full
  echo more >> reports/r.md
  gate --reuse
  case $a5_inert in
    *'['*) assert_eq "A5: a bracket in HARNESS_REUSE_INERT_PATHS reuses nothing" "$RC" 2
           assert_has "A5: saying the list cannot be read" "$OUT" "a HARNESS_REUSE_INERT_PATHS pattern cannot be read" ;;
    *) assert_eq "A5: the same reuse with no bracket is accepted" "$RC" 0 ;;
  esac
  done_reuse
done

reuse_repo "$REUSE_SELECTOR"
echo two >> src/a.ts
gate --changed
assert_eq "with a selector, the evidence is a selection" "$(stamp_field mode)" "changed"
echo more >> reports/r.md
gate --reuse
assert_eq "a selection the selector still asks for is reused" "$RC" 0
assert_eq "recording that the evidence was a selection" "$(stamp_field evidence_mode)" "changed"
assert_eq "and its profile, scoped" "$(stamp_field profile)" "scoped"
assert_eq "and keeping its targets" "$(stamp_field target)" "spec/a.test.ts"
assert_has "the selector read this change" "$(cat "$SIG/selector.in")" "reports/r.md"
echo more >> docs/d.md
printf 'spec/a.test.ts\nspec/b.test.ts\n' > "$SIG/answer"
gate --reuse
assert_eq "a target the evidence did not run refuses" "$RC" 2
assert_has "naming it" "$OUT" "    spec/b.test.ts"
printf 'FULL wide\n' > "$SIG/answer"
gate --reuse
assert_eq "a selector that now asks for the full suite refuses" "$RC" 2
assert_has "saying so" "$OUT" "FULL wide"
: > "$SIG/fail"
gate --reuse
assert_eq "a selector that fails refuses" "$RC" 2
assert_has "as a full requirement" "$OUT" "FULL selector_failed"
done_reuse

reuse_repo "$REUSE_SELECTOR"
echo two >> src/a.ts
gate --changed
echo more >> reports/r.md
gate --reuse
stamp_set evidence_mode docs-only
echo more >> docs/d.md
gate --reuse
assert_eq "a reused stamp whose evidence ran no test is refused" "$RC" 2
assert_has "as no stamp a gate wrote" "$OUT" "not one a 0.29.0 gate wrote"
done_reuse

# Trust: the list is the authority's alone, and a trust error turns reuse off.
reuse_repo
set_list HARNESS_REUSE_INERT_PATHS ""
git add -A && git -c core.hooksPath=/dev/null commit -qm no-list
git switch -q master && git reset -q --hard feature && git switch -q feature
set_list HARNESS_REUSE_INERT_PATHS "reports/**"
gate --full
echo more >> reports/r.md
BEFORE=$(cat .harness/stamp)
gate --reuse
assert_eq "an inert list only the working tree declares enables nothing" "$RC" 2
assert_has "reuse is off" "$OUT" "--reuse is off"
assert_has "saying a change cannot declare its own" "$OUT" "a change cannot declare its own inert"
assert_eq "and the stamp is left as it was" "$(cat .harness/stamp)" "$BEFORE"
done_reuse

reuse_repo
set_list HARNESS_REUSE_INERT_PATHS "reports/** docs/** notes/**"
echo two >> src/a.ts
gate --full
mkdir -p notes && echo n > notes/n.md
gate --reuse
assert_eq "a path the working tree's list adds is not inert" "$RC" 2
assert_has "naming it" "$OUT" "notes/n.md  - not in the default branch's"
done_reuse

reuse_repo
git switch -q master
mkdir -p tools && echo ': nothing' > tools/lists.sh
printf '. ./tools/lists.sh\n' >> scripts/harness/config.sh
git add -A && git -c core.hooksPath=/dev/null commit -qm sourced
git switch -q feature && git reset -q --hard master
echo two >> src/a.ts
gate --full
echo more >> reports/r.md
gate --reuse
assert_eq "a trust error turns reuse off" "$RC" 2
assert_has "saying why" "$OUT" "a trust error"
done_reuse

# Inert paths: never code, a trigger, the harness, the hook, config.sh or a test,
# whatever the list says.
for RU_PATH in src/notes/n.md reports/deps.lock scripts/harness/notes.md .githooks/README reports/r.test.ts; do
  reuse_ready
  mkdir -p "$(dirname "$RU_PATH")" && echo x > "$RU_PATH"
  gate --reuse
  assert_eq "$RU_PATH is never inert" "$RC" 2
  assert_has "and is named" "$OUT" "$RU_PATH  - "
  done_reuse
done
# N-1 (0.32.1): the policy files are never inert either. A list that names them,
# with a directory or outright, used to let one through on tests that ran before
# it, on the branch's side and on the base's; a second reuse is judged the same.
for RU_PATH in docs/harness/mandatory-steps.md docs/Harness/steps.md AGENTS.md pkg/CLAUDE.md docs/REVIEW.md .claude/settings.json .mcp.json; do
  reuse_ready "$RU_POLICY"
  mkdir -p "$(dirname "$RU_PATH")" && echo x > "$RU_PATH"
  gate --reuse
  assert_eq "N-1: $RU_PATH is not inert, listed or not" "$RC" 2
  assert_has "N-1: and is named as policy" "$OUT" "$RU_PATH  - a policy file"
  done_reuse
done
for RU_PATH in docs/harness/mandatory-steps.md AGENTS.md; do
  reuse_ready "$RU_POLICY"
  git switch -q master && mkdir -p "$(dirname "$RU_PATH")" && echo x > "$RU_PATH" && git add -- "$RU_PATH" && git -c core.hooksPath=/dev/null commit -qm policy
  git switch -q feature && git -c core.hooksPath=/dev/null merge -q --no-edit master
  gate --reuse
  assert_eq "N-1: nor when the base brings $RU_PATH in" "$RC" 2
  assert_has "N-1: which is said of what came in" "$OUT" "what came in holds policy files"
  assert_has "N-1: naming $RU_PATH" "$OUT" "    $RU_PATH"
  done_reuse
done
reuse_ready "$RU_POLICY"
gate --reuse
assert_eq "N-1: the same list still reuses across a report" "$RC" 0
echo x > AGENTS.md
gate --reuse
assert_eq "N-1: and a reuse of that reuse does not cross a policy file" "$RC" 2
done_reuse

reuse_ready
echo '# tweak' >> scripts/harness/config.sh
gate --reuse
assert_eq "config.sh is never inert" "$RC" 2
assert_has "it needs tests" "$OUT" "scripts/harness/config.sh  - needs tests"
done_reuse

# Lifecycle and concurrency (C4).
reuse_ready
gate bad
assert_eq "a run that fails between the evidence and the reuse" "$RC" 1
gate --reuse
assert_eq "leaves nothing to reuse" "$RC" 2
assert_has "saying so" "$OUT" "no verification on record"
done_reuse

reuse_ready
HOLD=1 $VSH scripts/harness/verify unit >/dev/null 2>&1 &
PID=$!
wait_for "$SIG/gates.$PID"
gate --reuse
assert_eq "a second run in the worktree is refused while one holds the lock" "$RC" 2
assert_has "naming the holder's pid and the lock's path" "$OUT" "held by pid $PID"
: > "$SIG/go"
set +e; wait "$PID"; RC=$?; set -e
assert_eq "and the run that held it passes" "$RC" 0
assert_file "with its stamp" .harness/stamp
assert_nofile "and gives the lock back" .harness/verify.lock
done_reuse

reuse_ready
HOLD=1 $VSH scripts/harness/verify --reuse > "$SIG/reuse.out" 2>&1 &
PID=$!
wait_for "$SIG/gates.$PID"
assert_nofile "a reuse in progress holds the stamp, so none is on record" .harness/stamp
gate bad
assert_eq "a run while a reuse holds the lock is refused" "$RC" 2
assert_has "naming the holder" "$OUT" "held by pid $PID"
: > "$SIG/go"
set +e; wait "$PID"; RC=$?; set -e
assert_eq "and the reuse publishes untouched" "$RC" 0
assert_file "so its evidence stands" .harness/stamp
assert_eq "with nothing held left" "$(ls .harness | grep -c 'stamp.held' || :)" "0"
assert_has "recorded as reused, never withdrawn" "$(last_event)" '"mode": "reused"'
done_reuse

reuse_ready
HOLD=1 $VSH scripts/harness/verify --reuse >/dev/null 2>&1 &
PID=$!
wait_for "$SIG/gates.$PID"
gate unit
assert_eq "a run cannot replace the evidence a reuse is publishing" "$RC" 2
assert_has "naming the holder" "$OUT" "held by pid $PID"
: > "$SIG/go"
set +e; wait "$PID"; RC=$?; set -e
assert_eq "so the reuse publishes" "$RC" 0
assert_file "and the stamp is its own" .harness/stamp
done_reuse

# What a reuse holds can go before it publishes at all: the check that runs
# before the rename. A second run can no longer do it - that is what the lock
# closed - so the test removes it itself.
reuse_ready
HOLD=1 $VSH scripts/harness/verify --reuse > "$SIG/reuse.out" 2>&1 &
PID=$!
wait_for "$SIG/gates.$PID"
rm -f .harness/stamp.held.*
: > "$SIG/go"
set +e; wait "$PID"; RC=$?; set -e
assert_eq "a reuse whose held evidence is gone before it publishes fails" "$RC" 1
assert_nofile "and publishes nothing" .harness/stamp
assert_has "recorded as withdrawn" "$(last_event)" '"reason": "withdrawn"'
done_reuse

# What a reuse holds can still vanish while it renames the stamp into place. A
# second run can no longer do it - that is what the lock closed - so the test
# removes it itself: the condition is the same, and the check after the rename
# takes the stamp back.
reuse_ready
pause_shims
PATH="$SIG/bin:$PATH" PAUSE_MV='*stamp.draft.* */.harness/stamp' \
  $VSH scripts/harness/verify --reuse > "$SIG/reuse.out" 2>&1 &
PID=$!
wait_for "$SIG/mv_waiting"
gate bad
assert_eq "a run during the reuse's rename is refused" "$RC" 2
rm -f .harness/stamp.held.*
: > "$SIG/go_mv"
set +e; wait "$PID"; RC=$?; set -e
assert_eq "a reuse whose held evidence went as it renames fails" "$RC" 1
assert_nofile "which takes the stamp back" .harness/stamp
assert_has "recorded as withdrawn" "$(last_event)" '"reason": "withdrawn"'
done_reuse

# The same, with the reuse sent TERM during the rename: the shell runs the trap
# only once the rename is done, so the trap takes the stamp back.
reuse_ready
pause_shims
PATH="$SIG/bin:$PATH" PAUSE_MV='*stamp.draft.* */.harness/stamp' \
  $VSH scripts/harness/verify --reuse >/dev/null 2>&1 &
PID=$!
wait_for "$SIG/mv_waiting"
gate bad
assert_eq "a run during the rename is refused" "$RC" 2
kill -TERM "$PID"
: > "$SIG/go_mv"
set +e; wait "$PID"; RC=$?; set -e
assert_eq "a reuse interrupted as it renames its stamp fails" "$([ "$RC" -ne 0 ] && echo failed)" "failed"
assert_nofile "and leaves no stamp" .harness/stamp
assert_nofile "and releases its lock" .harness/verify.lock
done_reuse

# The same, with a second TERM while the trap cleans up - a double Ctrl-C. The
# trap stops at its first removal of what the reuse holds, which comes before the
# stamp's: the second signal must not cut it short there.
reuse_ready
pause_shims
PATH="$SIG/bin:$PATH" PAUSE_MV='*stamp.draft.* */.harness/stamp' \
  PAUSE_RM='-f */.harness/stamp.held.*' \
  $VSH scripts/harness/verify --reuse >/dev/null 2>&1 &
PID=$!
wait_for "$SIG/mv_waiting"
kill -TERM "$PID"
: > "$SIG/go_mv"
wait_for "$SIG/rm_waiting"
kill -TERM "$PID"
: > "$SIG/go_rm"
set +e; wait "$PID"; RC=$?; set -e
assert_eq "a reuse sent a second TERM as it cleans up exits 143" "$RC" 143
assert_nofile "and leaves no stamp" .harness/stamp
assert_eq "nor anything it held or drafted" "$(ls .harness | grep -c 'stamp\.' || :)" "0"
assert_has "and its cleanup ran to the end: the run is recorded" "$(last_event)" '"exit_code": 143'
assert_nofile "and the lock is released" .harness/verify.lock
done_reuse

# A reuse that publishes while a run starts used to be the race the held stamp
# guarded against. With the lock, no second run starts: the reuse publishes its
# own evidence and the run that would have taken it is refused.
reuse_ready
HOLD=1 $VSH scripts/harness/verify --reuse >/dev/null 2>&1 &
PID=$!
wait_for "$SIG/gates.$PID"
gate bad
assert_eq "the run that would have removed what the reuse holds is refused" "$RC" 2
assert_has "naming the holder" "$OUT" "held by pid $PID"
: > "$SIG/go"
set +e; wait "$PID"; RC=$?; set -e
assert_eq "so the reuse publishes" "$RC" 0
assert_file "and its stamp stands" .harness/stamp
assert_eq "with nothing left held" "$(ls .harness | grep -c 'stamp.held' || :)" "0"
done_reuse

# The stamp is judged, then taken: one replaced in between is not the one judged.
reuse_ready
pause_shims
PATH="$SIG/bin:$PATH" PAUSE_MV='*/.harness/stamp */.harness/stamp.held.*' \
  $VSH scripts/harness/verify --reuse > "$SIG/reuse.out" 2>&1 &
PID=$!
wait_for "$SIG/mv_waiting"
stamp_set at 2026-01-01T00:00:00Z
: > "$SIG/go_mv"
set +e; wait "$PID"; RC=$?; set -e
assert_eq "a stamp replaced between the judgment and the take is not reused" "$RC" 1
assert_has "saying it changed" "$(cat "$SIG/reuse.out")" "changed or went"
assert_has "recorded as evidence_changed" "$(last_event)" '"reason": "evidence_changed"'
assert_nofile "and nothing is published" .harness/stamp
done_reuse

reuse_ready
: > "$SIG/gates_fail"
gate --reuse
assert_eq "a reuse whose gates fail fails" "$RC" 1
assert_nofile "and leaves no stamp" .harness/stamp
done_reuse

reuse_ready
HOLD=1 $VSH scripts/harness/verify --reuse >/dev/null 2>&1 &
PID=$!
wait_for "$SIG/gates.$PID"
kill -TERM "$PID"
: > "$SIG/go"
set +e; wait "$PID"; set -e
assert_nofile "an interrupted reuse leaves no stamp" .harness/stamp
assert_eq "and holds nothing" "$(ls .harness | grep -c 'stamp.held' || :)" "0"
assert_nofile "and gives the lock back" .harness/verify.lock
done_reuse

reuse_repo
mkdir -p .harness
: > ".harness/stamp.held.$$.abcdef"
gate unit
assert_nofile "every run that starts removes what a reuse holds, live or not" ".harness/stamp.held.$$.abcdef"
done_reuse

# Compatibility: a 0.28.0 stamp names no tree.
reuse_repo
printf '2026-01-01 10:00:00 | feature | --full\n' > .harness/verified
echo more >> reports/r.md
gate --reuse
assert_eq "a 0.28.0 stamp is not reused" "$RC" 2
assert_has "it names no tree" "$OUT" "names no tree"
assert_file "and is left in place" .harness/verified
done_reuse

# No authority commit: nothing says which paths are inert.
reuse_ready
git branch -q -m master trunk
gate --reuse
assert_eq "with no authority commit, nothing is reused" "$RC" 2
assert_has "saying why" "$OUT" "no authority commit"
done_reuse
}

if part sh; then VSH=sh; reuse_suite; fi
if command -v dash >/dev/null 2>&1 && part dash; then VSH=dash; reuse_suite; fi
unset VSH
fi # want reuse

if want hidden; then
# ------------------------------------------- what git is told not to look at ----
echo ""
echo "entries git does not look at"

# assume-unchanged: the index keeps the old blob while the tests read the new file.
new_repo; with_gate
mkdir -p src && echo one > src/a.ts && echo two > src/b.ts
git add . && git -c core.hooksPath=/dev/null commit -qm base
git update-index --assume-unchanged src/a.ts
echo edited >> src/a.ts
gate unit
assert_eq "an assume-unchanged file in the checkout is refused" "$RC" 2
assert_has "naming it" "$OUT" "src/a.ts"
assert_has "and the way out" "$OUT" "git update-index --no-assume-unchanged"
assert_nofile "with no stamp" .harness/stamp
git update-index --no-assume-unchanged src/a.ts
git update-index --skip-worktree src/b.ts
echo edited >> src/b.ts
gate unit
assert_eq "a skip-worktree file present in the checkout is refused" "$RC" 2
assert_has "naming it" "$OUT" "src/b.ts"
assert_has "and the way out" "$OUT" "--no-skip-worktree"
git update-index --no-skip-worktree src/b.ts
gate unit
assert_eq "once git sees them again, the run verifies" "$RC" 0
# A name git has to quote - a newline in it - cannot be checked safely, so it is
# refused whatever its flag: split on the newline, it read as two names, one
# absent and one unflagged, and slipped through.
NL='src/new
line.ts'
echo three > "$NL"
git add "$NL" && git -c core.hooksPath=/dev/null commit -qm newline
git update-index --skip-worktree "$NL"
echo edited >> "$NL"
gate unit
assert_eq "a flagged file with a newline in its name is refused" "$RC" 2
assert_has "naming it as git quotes it" "$OUT" '"src/new\nline.ts"'
done_repo

# A sparse checkout leaves files out on purpose, with skip-worktree set and the
# file absent: both sides agree, and nothing is refused.
new_repo; with_gate
mkdir -p src lib && echo one > src/a.ts && echo two > lib/b.ts
git add . && git -c core.hooksPath=/dev/null commit -qm base
git sparse-checkout set --cone src scripts >/dev/null 2>&1
assert_nofile "a sparse checkout leaves lib/ out" lib/b.ts
gate unit
assert_eq "and the run verifies normally" "$RC" 0
assert_file "recording a stamp" .harness/stamp
# The gate's own lock is a file outside the sparse definition too: `add` needs
# `--sparse` for it, and so does the `rm` that takes it back out, or the stamp
# names a tree no commit can have. Compared with a tree built here, the same way.
assert_eq "naming the tree without the gate's own lock" \
  "$(stamp_field tree)" \
  "$(git add -A --sparse && git rm -r -q --cached --ignore-unmatch --sparse -- .harness && git write-tree)"
done_repo

# A tree that changed during the run is not always a gate or a test that wrote: a
# git filter that does not answer the same twice changes it as well.
new_repo; with_gate
ND=$(mktemp)
printf '#!/bin/sh\ncat\necho "$$"\n' > "$ND"
git config filter.nd.clean "sh $ND"
printf 'n.txt filter=nd\n' > .gitattributes
echo x > n.txt
gate unit
assert_eq "a filter that is not deterministic changes the tree mid-run" "$RC" 1
assert_has "and the message names it as a possible cause" "$OUT" "clean or smudge filter"
assert_nofile "with no stamp" .harness/stamp
rm -f "$ND"
done_repo

fi # want hidden
if want hookcheck; then
# ------------------------------------------------------------ the hook check ----
echo ""
echo "the hook check"

hook_check_repo() {
  new_repo; with_gate
  mkdir -p .githooks
  cp "$HOME_DIR/core/pre-commit" .githooks/pre-commit
  cp "$HOME_DIR/core/pre-merge-commit" .githooks/pre-merge-commit
  chmod +x .githooks/pre-commit .githooks/pre-merge-commit
  git config core.hooksPath .githooks
}

hook_check_repo
gate --check-hook
assert_eq "an armed hook passes the check" "$RC" 0
assert_has "saying where git runs it from" "$OUT" ".githooks/pre-commit"
gate unit
assert_eq "and a run says nothing about it" "$RC" 0
assert_no "no notice" "$OUT" "norma doctor"
BEFORE=$(cat .harness/stamp)
gate --check-hook
assert_eq "the check leaves the stamp alone" "$(cat .harness/stamp)" "$BEFORE"
git config core.hooksPath .githooks.
gate --check-hook
assert_eq "a core.hooksPath that names nothing fails the check" "$RC" 1
assert_has "saying so" "$OUT" "does not exist"
gate unit
assert_eq "a run still verifies" "$RC" 0
assert_has "with a one-line notice" "$OUT" "run 'norma doctor' for the full diagnosis"
set +e; OUT=$(${VSH:-sh} scripts/harness/verify unit 2>&-); RC=$?; set -e
assert_eq "the notice with stderr closed leaves the exit code alone" "$RC" 0
set +e; OUT=$(${VSH:-sh} scripts/harness/verify --bogus 2>&-); RC=$?; set -e
assert_eq "a usage error with stderr closed still exits 2" "$RC" 2
set +e; ERR=$(${VSH:-sh} scripts/harness/verify --bogus 2>&1 >/dev/null); set -e
assert_has "and with stderr open the usage is still on it" "$ERR" "harness: name the tests that touch this task."
rm -f .harness/stamp
set +e; OUT=$(${VSH:-sh} scripts/harness/verify unit 2>&-); RC=$?; set -e
assert_eq "a run with stderr closed still passes" "$RC" 0
assert_has "and still records its stamp" "$(cat .harness/stamp 2>/dev/null)" "mode=selected"
OTHER=$(mktemp -d)
mkdir -p "$OTHER/.githooks" && cp .githooks/pre-commit "$OTHER/.githooks/pre-commit"
git config core.hooksPath "$OTHER/.githooks"
gate --check-hook
assert_eq "an absolute path to another checkout fails the check" "$RC" 1
assert_has "saying why" "$OUT" "absolute path"
rm -rf "$OTHER"
git config --unset core.hooksPath
gate --check-hook
assert_eq "an unset core.hooksPath fails the check" "$RC" 1
assert_has "saying so" "$OUT" "not set"
git config core.hooksPath .githooks
chmod -x .githooks/pre-commit
gate --check-hook
assert_eq "a hook that is not executable fails the check" "$RC" 1
assert_has "saying so" "$OUT" "not executable"
rm .githooks/pre-commit
gate --check-hook
assert_eq "a missing hook fails the check" "$RC" 1
assert_has "saying so" "$OUT" "missing"
cp "$HOME_DIR/core/pre-commit" .githooks/pre-commit
chmod +x .githooks/pre-commit
rm .githooks/pre-merge-commit
gate --check-hook
assert_eq "a missing merge hook fails the check" "$RC" 1
assert_has "saying a conflict-free merge would skip the gate" "$OUT" "a conflict-free merge commits with no hook"
printf '#!/bin/sh\nexit 1\n' > .githooks/pre-merge-commit
chmod -x .githooks/pre-merge-commit
gate --check-hook
assert_eq "a merge hook git cannot execute fails it too" "$RC" 1
assert_has "saying git skips it" "$OUT" "pre-merge-commit is not executable"
printf 'harness_test_selected() { return 1; }\n' >> scripts/harness/config.sh
gate unit
assert_eq "the notice never changes the verdict of a failing run" "$RC" 1
assert_has "though it is printed" "$OUT" "norma doctor"
done_repo

# A sparse checkout that leaves .githooks/ out leaves git with no hook to run.
hook_check_repo
mkdir -p src && echo one > src/a.ts
git add . && git -c core.hooksPath=/dev/null commit -qm base
git sparse-checkout set --cone src scripts >/dev/null 2>&1
gate --check-hook
assert_eq "a sparse checkout without .githooks/ fails the check" "$RC" 1
assert_has "saying the hook is missing" "$OUT" "pre-commit is missing"
done_repo


fi # want hookcheck
if want land; then
# --------------------------------------------------------- the land script ----
if part 1; then
echo ""
echo "the land script"
fi # part 1

# land talks to GitHub only through gh, so a fake gh on PATH stands in for it: it
# logs every call and answers from the environment - MAIN_* for the pull request
# being landed, CO_* for the companion in a repository named */site. sleep and
# osascript are stubbed too, so the polling costs nothing and no notification
# reaches the desktop of whoever runs the suite.
FAKE_BIN=$(mktemp -d)
cat > "$FAKE_BIN/gh" <<'EOF'
#!/bin/sh
printf '%s token=%s\n' "$*" "${GH_TOKEN:-none}" >> "$FAKE_LOG"
case "$1 $2" in
  "auth token") [ "$4" = "${FAKE_ACCOUNT:-me}" ] && [ -n "${FAKE_TOKEN:-}" ] && echo "$FAKE_TOKEN" && exit 0; exit 1 ;;
  "api --paginate")
    # a pull request's comments and its reviews: land's own --jq ($5), run over the
    # JSON arrays in the files OWNER_COMMENTS and OWNER_REVIEWS -
    # OWNER_LATE only from the read OWNER_LATE_FROM (2) of the comments on, one
    # posted while land waited. COMMENTS_FAIL and REVIEWS_FAIL: lists that cannot be read.
    case "$3" in
      */issues/*/comments*|*/pulls/*/reviews*)
        k=reviews; case "$3" in */comments*) k=comments ;; esac
        if [ $k = comments ]; then
          [ -z "${COMMENTS_FAIL:-}" ] || exit 1
          n=$(( $(cat "$FAKE_LOG.comments" 2>/dev/null || echo 0) + 1 )); echo $n > "$FAKE_LOG.comments"
          [ -z "${OWNER_COMMENTS:-}" ] || jq -r "$5" "$OWNER_COMMENTS"
          [ -z "${OWNER_LATE:-}" ] || [ $n -lt "${OWNER_LATE_FROM:-2}" ] || jq -r "$5" "$OWNER_LATE"
        else
          [ -z "${REVIEWS_FAIL:-}" ] || exit 1
          [ -z "${OWNER_REVIEWS:-}" ] || jq -r "$5" "$OWNER_REVIEWS"
        fi
        exit 0 ;;
      # review rounds: PR_COMMITS are the pull request's commits; FAILED lists one
      # sha per failing norma/review posted on it - twice for one overwritten -
      # among a passing one, a pending one and another context's failure, all run
      # through land's own --jq. FORCE_PUSHED puts a force push in the timeline,
      # BASE_CHANGED a change of base. FAILED_LATE adds failing verdicts from the
      # second reading of the timeline on: posted while CI ran.
      */pulls/*/commits*) [ -z "${COMMITS_FAIL:-}" ] || exit 1; echo "${PR_COMMITS:-abcdef0123456789}" | tr , '\n'; exit 0 ;;
      */issues/*/timeline*)
        [ -z "${TIMELINE_FAIL:-}" ] || exit 1
        n=$(cat "$FAKE_LOG.timeline" 2>/dev/null || echo 0); echo $((n + 1)) > "$FAKE_LOG.timeline"
        ev=commented; [ -z "${FORCE_PUSHED:-}" ] || ev=head_ref_force_pushed
        [ -z "${BASE_CHANGED:-}" ] || ev=base_ref_changed
        printf '[{"event": "committed"}, {"event": "%s"}]\n' "$ev" | jq -r "$5"; exit 0 ;;
      */commits/*/statuses*)
        [ -z "${STATUSES_FAIL:-}" ] || exit 1
        s=${3#*/commits/}; s=${s%%/*}
        f=${FAILED:-}
        [ -z "${FAILED_LATE:-}" ] || [ "$(cat "$FAKE_LOG.timeline" 2>/dev/null || echo 0)" -lt 2 ] || f="$f,$FAILED_LATE"
        printf '%s\n' "$f" | tr , '\n' | jq -Rn --arg s "$s" '[inputs | select(. == $s) | {context: "norma/review", state: "failure"}]
          + [{context: "norma/review", state: "success"}, {context: "norma/review", state: "pending"}, {context: "ci", state: "failure"}]' \
          | jq -r "$5"; exit 0 ;;
    esac
    [ -z "${FILES_FAIL:-}" ] || exit 1
    # the companion's files are CO_FILES, one name per line
    case "$3" in */site/*) echo "${CO_FILES-index.md}" | tr , '\n'; exit 0 ;; esac
    # The pull request's files as GitHub answers them: objects, a rename carrying
    # both of its names in previous_filename. FILES are the names, PREV the old name
    # of the first of them. Run through land's own --jq ($5), the way the --json
    # checks below are: a stub that answered the lines land hoped for would pass on a
    # typo in that expression.
    files=${FILES-src/a.ts}
    [ -n "$files" ] || exit 0
    printf '%s\n' "$files" | tr , '\n' | jq -Rn --arg prev "${PREV%%,*}" '
      [inputs | {filename: .}]
      | to_entries
      | map({filename: .value.filename}
            + (if .key == 0 and $prev != "" then {previous_filename: $prev} else {} end))' \
      | jq -r "$5" ;;
  "pr view")
    p=MAIN; case "$5" in */site) p=CO ;; esac
    # a merge GitHub made although gh answered it with an error (MERGE_LOST,
    # CO_MERGE_LOST): from then on its state is LOST_STATE - MERGED by default,
    # unreadable a read that fails, flip MERGED and OPEN by turns - and its head
    # LOST_HEAD, when given, unreadable a read that fails.
    lost=""; grep -qx "$3" "$FAKE_LOG.lost" 2>/dev/null && lost=1
    case "$7" in
      # STATE_FAIL: the pull request's state cannot be read at all
      state)
        [ -z "${STATE_FAIL:-}" ] || [ $p = CO ] || exit 1
        if [ -n "$lost" ]; then
          [ "${LOST_STATE:-MERGED}" != unreadable ] || exit 1
          if [ "${LOST_STATE:-}" = flip ]; then
            k=$(( $(cat "$FAKE_LOG.flip" 2>/dev/null || echo 0) + 1 )); echo $k > "$FAKE_LOG.flip"
            [ $((k % 2)) = 1 ] && echo MERGED || echo OPEN
          else echo "${LOST_STATE:-MERGED}"; fi
        else eval "echo \${${p}_STATE:-OPEN}"; fi ;;
      mergeable) eval "echo \${${p}_MERGEABLE:-MERGEABLE}" ;;
      # after an update the new head appears at once, or (HEAD_LAG) two reads later.
      # HEAD_SHA=local is the commit checked out, as when an agent lands its own
      # branch; moving is that commit at the first read and another one after.
      headRefOid)
        if [ -n "$lost" ] && [ "${LOST_HEAD:-}" = unreadable ]; then exit 1
        elif [ -n "$lost" ] && [ -n "${LOST_HEAD:-}" ]; then echo "$LOST_HEAD"
        elif [ -e "$FAKE_LOG.updated" ]; then
          k=$(( $(cat "$FAKE_LOG.reads" 2>/dev/null || echo 0) + 1 )); echo $k > "$FAKE_LOG.reads"
          if [ -n "${HEAD_LAG:-}" ] && [ $k -le 2 ]; then echo abcdef0123456789; else echo "1234567890abcde$(cat "$FAKE_LOG.updated")"; fi
        elif [ "${HEAD_SHA:-}" = local ]; then git rev-parse HEAD
        elif [ "${HEAD_SHA:-}" = moving ]; then
          [ -e "$FAKE_LOG.moved" ] && echo fedcba9876543210 || { touch "$FAKE_LOG.moved"; git rev-parse HEAD; }
        else echo "${HEAD_SHA-abcdef0123456789}"; fi ;;
      # BEHIND: start - behind until updated; late - goes behind at the first
      # merge attempt, until updated; always - never catches up
      mergeStateStatus)
        case "${BEHIND:-}" in
          start) [ -e "$FAKE_LOG.updated" ] && echo CLEAN || echo BEHIND ;;
          late) [ -e "$FAKE_LOG.tried" ] && [ ! -e "$FAKE_LOG.updated" ] && echo BEHIND || echo CLEAN ;;
          always) echo BEHIND ;;
          *) echo CLEAN ;;
        esac ;;
      headRefName) echo feature ;;
      # the commit the pull request landed as: the one MERGE_RACE made, MERGE_OID,
      # or the head checked out - a merge onto a base that did not move
      mergeCommit)
        if [ -e "$FAKE_LOG.merged" ]; then cat "$FAKE_LOG.merged"
        elif [ -n "${MERGE_OID:-}" ]; then echo "$MERGE_OID"
        else git rev-parse HEAD; fi ;;
      changedFiles) echo "${CHANGED_FILES:-1}" ;;
      # a stacked pull request (8 or 9) is based on feature until something moves
      # it; CHILD_BASE says where it already points
      # BASE_NAME, when given, the main pull request's base as read (empty: unreadable)
      baseRefName) case "$3" in 8|9) echo "${CHILD_BASE:-feature}" ;; *) echo "${BASE_NAME-master}" ;; esac ;;
      # the base's tip as GitHub reports it: BASE_OID, or master in the bare
      # repository BASE_REMOTE, or master as origin has it here
      baseRefOid)
        if [ -n "${BASE_OID:-}" ]; then echo "$BASE_OID"
        elif [ -n "${BASE_REMOTE:-}" ]; then git --git-dir="$BASE_REMOTE" rev-parse master
        else git rev-parse refs/remotes/origin/master; fi ;;
    esac ;;
  # a comment on the pull request; COMMENT_FAIL, one that cannot be posted
  # INCIDENT_COMMENT_FAIL: only the comment that reports a merge landed unverified
  "pr comment")
    [ -z "${COMMENT_FAIL:-}" ] || exit 1
    case "$*" in *"LANDED UNVERIFIED"*) [ -z "${INCIDENT_COMMENT_FAIL:-}" ] || exit 1 ;; esac ;;
  "pr checks")
    # --help is how land learns whether this gh can read the buckets at all: GH_OLD_GH
    # answers with the help of one from before gh 2.50.0, where the flag is not there.
    case "$*" in *--help*)
      if [ -n "${GH_OLD_GH:-}" ]; then echo "      --watch   Watch checks until they finish"
      else echo "      --json strings   Output JSON with the specified fields"; fi
      exit 0 ;;
    esac
    # --json: what each check ended as, run through land's own --jq ($9). CHECKS_JSON
    # is the array - a cancelled job, one that ended skipped, one still pending -
    # CHECKS_JSON_FAIL a read that fails, CHECKS_JSON_NOTHING one that succeeds and
    # answers nothing at all, and a value that is not JSON an answer jq cannot parse.
    case "$*" in *--json*)
      [ -z "${CHECKS_JSON_FAIL:-}" ] || exit 1
      [ -z "${CHECKS_JSON_NOTHING:-}" ] || exit 0
      json=${CHECKS_JSON:-}
      [ -n "$json" ] || json='[{"name":"ci","bucket":"pass"}]'
      # late: as the plain read below, a check that is still pending on the second
      # look and gone by the third - registered after a fast one went green.
      if [ "${CHECKS:-pass}" = late ]; then
        n=$(( $(cat "$FAKE_LOG.n" 2>/dev/null || echo 0) + 1 )); echo $n > "$FAKE_LOG.n"
        [ $n -eq 2 ] && json='[{"name":"slow","bucket":"pending"}]'
      fi
      printf '%s\n' "$json" > "$FAKE_LOG.checks"
      [ -z "${9:-}" ] || { jq -r "$9" < "$FAKE_LOG.checks" || exit 1; }
      exit 0 ;;
    esac
    [ "${CHECKS:-pass}" = pass ] && exit 0
    # late: green, then a slower workflow registers a pending check, then green
    if [ "$CHECKS" = late ]; then
      case "$*" in *--watch*) exit 0 ;; esac
      n=$(( $(cat "$FAKE_LOG.n" 2>/dev/null || echo 0) + 1 )); echo $n > "$FAKE_LOG.n"
      [ $n -eq 2 ] && exit 8
      exit 0
    fi
    # none: gh's own words for a pull request no workflow ran on
    [ "$CHECKS" = none ] && { echo "no checks reported on the 'feature' branch" >&2; exit 1; }
    case "$*" in *--watch*) exit 1 ;; esac
    [ "${CHECKS:-pass}" = pending ] && exit 8
    exit 1 ;;
  "pr list") [ -z "${LIST_FAIL:-}" ] || exit 1; [ -z "${CHILDREN:-}" ] || echo "$CHILDREN" | tr , '\n' ;;
  # gh 2.46, the one Ubuntu ships: pr update-branch does not exist, and pr edit
  # fails on a deprecated GraphQL field even when it applied the change. land goes
  # through the REST API for both, which no gh version changes.
  "pr edit") echo "GraphQL: Projects (classic) is being deprecated (repository.pullRequest.projectCards)" >&2; exit 1 ;;
  "pr update-branch") echo 'unknown command "update-branch" for "gh pr"' >&2; exit 1 ;;
  # POST is a commit status - a review verdict -, PUT a pull request brought up to
  # date, PATCH one moved onto another base, and DELETE a branch deleted
  "api -X")
    case "$3" in
      POST)
        [ -z "${STATUS_FAIL:-}" ] || exit 1
        case "$*" in *norma/landed*) [ -z "${LANDED_STATUS_FAIL:-}" ] || exit 1 ;; esac ;;
      PUT)
        [ -z "${UPDATE_FAIL:-}" ] || exit 1
        # every update is a new commit, so a new head
        echo $(( $(cat "$FAKE_LOG.updated" 2>/dev/null || echo 0) + 1 )) > "$FAKE_LOG.updated" ;;
      PATCH) [ -z "${EDIT_FAIL:-}" ] || exit 1 ;;
      *) [ -z "${DELETE_FAIL:-}" ] || exit 1 ;;
    esac ;;
  # the merge methods the companion's repository allows, and those the rules on
  # its base leave (CO_RULES_FAIL: the 403 of a private repository on the free plan)
  "api repos/me/site") [ -z "${CO_REPO_FAIL:-}" ] || exit 1; echo "${CO_ALLOWED-merge squash rebase}" ;;
  "api repos/me/site/rules/branches/"*)
    [ -z "${CO_RULES_FAIL:-}" ] || { echo "gh: Upgrade to GitHub Pro (HTTP 403)" >&2; exit 1; }
    echo "${CO_RULED-merge squash rebase}" ;;
  # norma/review on a head: REVIEW is its state, REVIEW_DESC its description with
  # commas for spaces; no REVIEW is no status at all
  "api repos/me/app/commits/"*/status\?*)
    [ -z "${REVIEW_FAIL:-}" ] || exit 1
    [ -z "${REVIEW:-}" ] || echo "$REVIEW $(echo "${REVIEW_DESC:-blocking=0,unresolved=0}" | tr , ' ')" ;;
  # the parents of an updated head: the head before the update and the base's tip,
  # or UPDATE_PARENTS (commas for spaces); COMPARE is where that tip stands to the
  # base: identical or ahead when it is on it
  "api repos/me/app/commits/"*)
    if [ -n "${UPDATE_PARENTS:-}" ]; then echo "$UPDATE_PARENTS" | tr , ' '; exit 0; fi
    k=$(cat "$FAKE_LOG.updated")
    if [ "$k" -gt 1 ]; then p="1234567890abcde$((k - 1))"
    elif [ "${HEAD_SHA:-}" = local ]; then p=$(git rev-parse HEAD)
    else p="${HEAD_SHA-abcdef0123456789}"; fi
    echo "$p 0123456789fedcba" ;;
  "api repos/me/app/compare/0123456789fedcba...master") echo "${COMPARE-identical}" ;;
  # the pull request's commit count: PR_COMMIT_COUNT, or as many as PR_COMMITS
  "api repos/me/app/pulls/"*) echo "${PR_COMMIT_COUNT:-$(echo "${PR_COMMITS:-abcdef0123456789}" | tr , '\n' | wc -l | tr -d ' ')}" ;;
  # its config.sh at a head git does not have: the file PR_CONF, none (a 404)
  # without it, or PR_CONF_FAIL - a read that fails
  "api repos/me/app/contents/"*)
    [ -z "${PR_CONF_FAIL:-}" ] || { echo "gh: Server Error (HTTP 502)" >&2; exit 1; }
    [ -n "${PR_CONF:-}" ] || { echo "gh: Not Found (HTTP 404)" >&2; exit 1; }
    cat "$PR_CONF" ;;
  "api repos/"*)
    [ -z "${REF_GONE:-}" ] || { echo "gh: Not Found (HTTP 404)" >&2; exit 1; }
    [ -z "${REF_FORBIDDEN:-}" ] || { echo "gh: Forbidden (HTTP 403)" >&2; exit 1; } ;;
  "pr merge")
    case "$*" in *--match-head-commit*) [ -z "${HEAD_MOVED:-}" ] || exit 1 ;; esac
    case "$3" in 3) [ -z "${CO_MERGE_FAIL:-}" ] || exit 1 ;; esac
    case "${BEHIND:-}" in
      start) [ -e "$FAKE_LOG.updated" ] || exit 1 ;;
      late) [ -e "$FAKE_LOG.tried" ] || { touch "$FAKE_LOG.tried"; exit 1; } ;;
      always) exit 1 ;;
    esac
    # MERGE_RACE: another pull request lands on master in BASE_REMOTE between land's
    # check and this merge, and the merge combines the two, as GitHub would without
    # the strict rule
    if [ -n "${MERGE_RACE:-}" ]; then
      # Built in BASE_REMOTE alone, as GitHub would: the commit exists in this
      # checkout only once land fetches it.
      head=$(git rev-parse HEAD)
      git push -q --no-verify "$BASE_REMOTE" "$head:refs/heads/race-head" 2>/dev/null
      rg() { git --git-dir="$BASE_REMOTE" "$@"; }
      tip=$(rg rev-parse master)
      blob=$(echo other | rg hash-object -w --stdin)
      GIT_INDEX_FILE="$FAKE_LOG.idx" rg read-tree "$tip"
      GIT_INDEX_FILE="$FAKE_LOG.idx" rg update-index --add --cacheinfo "100644,$blob,OTHER.md"
      other=$(rg commit-tree -p "$tip" -m other "$(GIT_INDEX_FILE="$FAKE_LOG.idx" rg write-tree)")
      merged=$(rg commit-tree -p "$other" -p "$head" -m merged "$(rg merge-tree --write-tree "$other" "$head")")
      rg update-ref refs/heads/master "$merged"
      rg update-ref -d refs/heads/race-head
      echo "$merged" > "$FAKE_LOG.merged"
    fi
    # MERGE_LOST (7) and CO_MERGE_LOST (the companion): GitHub merged it, and gh
    # answers with an error all the same - a timeout after the write
    lost=${MERGE_LOST:-}; case "$3" in 3) lost=${CO_MERGE_LOST:-} ;; esac
    [ -z "$lost" ] || { echo "$3" >> "$FAKE_LOG.lost"; exit 1; }
    exit 0 ;;
esac
EOF
printf '#!/bin/sh\nexit 0\n' > "$FAKE_BIN/sleep"
cp "$FAKE_BIN/sleep" "$FAKE_BIN/osascript"
# norma home is NORMA_HOME_FAKE: the norma installed on this machine. Without it,
# no norma - and never the real one, which would make a test depend on the machine.
printf '#!/bin/sh\n[ "$1" = home ] && [ -n "${NORMA_HOME_FAKE:-}" ] && echo "$NORMA_HOME_FAKE" && exit 0\nexit 1\n' > "$FAKE_BIN/norma"
chmod +x "$FAKE_BIN"/*

# run land with $LAND_ENV (space-separated VAR=value) on top of the fake gh,
# capturing stdout+stderr in $OUT, the exit code in $RC and gh's calls in $LOG.
# land reads config.sh from the default branch as origin has it, so the config a
# test wrote is first committed to master and origin/HEAD pointed at it, as a
# clone would have it - unless BRANCH_ONLY is set, which leaves it in the working
# tree the way a branch that edited it would. --no-verify: no hook is installed
# here, and one inherited from the machine's git config is not what is under test.
# GH_TOKEN and GITHUB_TOKEN are emptied: a token in the environment that runs the
# suite would change which account land asks for.
landing() {
  if [ -z "${BRANCH_ONLY:-}" ]; then
    git add scripts/harness/config.sh && git commit -qm config --no-verify --allow-empty
    git update-ref refs/remotes/origin/master HEAD
    git symbolic-ref refs/remotes/origin/HEAD refs/remotes/origin/master
  fi
  : > "$R/gh.log"; rm -f "$R/gh.log.n" "$R/gh.log.updated" "$R/gh.log.tried" "$R/gh.log.reads" "$R/gh.log.moved" "$R/gh.log.comments" "$R/gh.log.timeline" "$R/gh.log.merged" "$R/gh.log.idx" "$R/gh.log.lost" "$R/gh.log.flip"
  set +e
  OUT=$(env GH_TOKEN= GITHUB_TOKEN= $LAND_ENV FAKE_LOG="$R/gh.log" PATH="$FAKE_BIN:$PATH" \
    sh scripts/harness/land "$@" 2>&1)
  RC=$?
  set -e
  LOG=$(cat "$R/gh.log")
}

# --landing <pr>, asked the way landing() lands.
asking() {
  : > "$R/gh.log"; rm -f "$R/gh.log.moved" "$R/gh.log.comments"
  set +e
  OUT=$(env GH_TOKEN= GITHUB_TOKEN= $LAND_ENV FAKE_LOG="$R/gh.log" PATH="$FAKE_BIN:$PATH" \
    sh scripts/harness/land --landing "$@" 2>"$R/ask.err"); RC=$?
  ERR=$(cat "$R/ask.err"); LOG=$(cat "$R/gh.log")
  set -e
}
if part 1; then
new_repo; with_land
LAND_ENV=""
landing
assert_eq "refuses to run without a pull request" "$RC" 2
assert_has "and says how it is called" "$OUT" "usage: scripts/harness/land [--owner] <pr>"
landing 7 site#3
assert_eq "refuses a companion that names no repository" "$RC" 2
landing 7 me/site#x
assert_eq "and one whose number is not a number" "$RC" 2
landing 7 me/site#3 me/other#4
assert_eq "refuses more than one companion" "$RC" 2
landing 7 me/app#7
assert_eq "refuses the pull request as its own companion" "$RC" 2
landing 7 ME/App#7
assert_eq "however it is capitalised" "$RC" 2

landing 7
assert_eq "lands a green pull request" "$RC" 0
assert_has "merging exactly the commit that went green" "$LOG" \
  "pr merge 7 -R me/app --merge --match-head-commit abcdef0123456789"
assert_has "and says so" "$OUT" "merged me/app#7"
assert_has "having waited on its checks" "$LOG" "pr checks 7 -R me/app --watch"
# Before the merge the state is read once: a read can lag behind a merge, never
# run ahead of one, and a merge that a lagging OPEN lets through is pinned and
# refused. A second read only cost every land five seconds (I-1, finding 3).
assert_eq "reading its state once before the merge" "$(grep -c "pr view 7 -R me/app --json state " "$R/gh.log")" "1"

assert_has "deletes the merged branch" "$LOG" "api -X DELETE repos/me/app/git/refs/heads/feature"

# GitHub closes an open pull request whose base branch is deleted - it does not
# retarget it - so a stacked pull request is moved down before its base goes.
LAND_ENV="CHILDREN=8,9"
landing 7
assert_eq "lands the bottom of a stack" "$RC" 0
assert_has "moving the pull requests stacked on it onto its base" "$LOG" "api -X PATCH repos/me/app/pulls/8 -f base=master"
assert_has "every one of them" "$LOG" "api -X PATCH repos/me/app/pulls/9 -f base=master"
edit_at=$(grep -n "pulls/9 -f base=master" "$R/gh.log" | cut -d: -f1)
del_at=$(grep -n "api -X DELETE" "$R/gh.log" | cut -d: -f1)
assert_eq "before deleting the branch they were based on" \
  "$([ -n "$edit_at" ] && [ -n "$del_at" ] && [ "$edit_at" -lt "$del_at" ] && echo yes)" "yes"
LAND_ENV="CHILDREN=8 EDIT_FAIL=1"
landing 7
assert_eq "still lands when a stacked pull request cannot be moved" "$RC" 0
assert_no "but keeps the branch it depends on" "$LOG" "api -X DELETE"
assert_has "and says what to do" "$OUT" "kept branch feature, still the base of #8"
LAND_ENV="LIST_FAIL=1"
landing 7
assert_no "and keeps it when it cannot tell what depends on it" "$LOG" "api -X DELETE"
# A repository that deletes merged branches itself retargets what was stacked on
# them too, racing land's own move - which then fails although #8 is already on
# master and the branch is gone. That is a move, not a pull request left behind.
LAND_ENV="CHILDREN=8 EDIT_FAIL=1 CHILD_BASE=master DELETE_FAIL=1 REF_GONE=1"
landing 7
assert_eq "lands when GitHub moved the stacked pull request first" "$RC" 0
assert_has "reading where it points after the move failed" "$LOG" "pr view 8 -R me/app --json baseRefName"
assert_no "and does not claim it kept a branch that is gone" "$OUT" "kept branch"
assert_has "counting it as moved" "$OUT" "moved #8 onto master"
assert_no "nor that the delete failed" "$OUT" "could not delete"

# A repository that merges only branches that are up to date refuses a pull request
# whose base moved - before the wait, or during it, when another one lands first.
# land brings it up to date, and the update is a new head: pinned and tested again.
LAND_ENV="BEHIND=start"
landing 7
assert_eq "lands a pull request that is behind its base" "$RC" 0
assert_has "after bringing it up to date" "$LOG" "api -X PUT repos/me/app/pulls/7/update-branch -f expected_head_sha=abcdef0123456789"
assert_has "and saying why" "$OUT" "merges only branches that are up to date"
assert_has "pinned to the head the update produced" "$LOG" "pr merge 7 -R me/app --merge --match-head-commit 1234567890abcde1"
up_at=$(grep -n "pulls/7/update-branch" "$R/gh.log" | head -1 | cut -d: -f1)
# The fake's checks do not know which sha they are for, so "CI for the new head"
# is proven by order: the first watch comes after the update.
watch_at=$(grep -n "pr checks 7 -R me/app --watch" "$R/gh.log" | head -1 | cut -d: -f1)
assert_eq "whose CI it waited for" \
  "$([ -n "$up_at" ] && [ -n "$watch_at" ] && [ "$up_at" -lt "$watch_at" ] && echo yes)" "yes"
LAND_ENV="BEHIND=start HEAD_LAG=1"
landing 7
assert_eq "waits for the updated head to appear before pinning it" "$RC" 0
assert_has "and pins the new one, not the one read too early" "$LOG" "--match-head-commit 1234567890abcde1"
LAND_ENV="BEHIND=late"
landing 7
assert_eq "lands one that fell behind while its CI ran" "$RC" 0
assert_has "updating it after the refused merge" "$LOG" "api -X PUT repos/me/app/pulls/7/update-branch -f expected_head_sha=abcdef0123456789"
assert_has "and merging the updated head" "$LOG" "--match-head-commit 1234567890abcde1"
LAND_ENV="BEHIND=always"
landing 7
assert_eq "gives up on a base that never stops moving" "$RC" 1
assert_has "saying so" "$OUT" "still behind its base"
assert_eq "after three updates" "$(grep -c "pulls/7/update-branch" "$R/gh.log")" "3"
LAND_ENV="BEHIND=start UPDATE_FAIL=1"
landing 7
assert_eq "refuses when it cannot bring the pull request up to date" "$RC" 1
assert_has "and says so" "$OUT" "could not bring me/app#7 up to date"
assert_no "merging nothing" "$LOG" "pr merge"
LAND_ENV="HEAD_MOVED=1"
landing 7
assert_no "a refused merge does not guess at the reason" "$OUT" "a push after the checks passed?"

# A repository that deletes merged branches itself leaves nothing for land to
# delete; that is not a failure worth reporting.
LAND_ENV="DELETE_FAIL=1 REF_GONE=1"
landing 7
assert_eq "lands when GitHub already deleted the branch" "$RC" 0
assert_no "without claiming it could not delete it" "$OUT" "could not delete"
LAND_ENV="DELETE_FAIL=1"
landing 7
assert_has "but says so when the branch is really still there" "$OUT" "could not delete branch feature"
LAND_ENV="DELETE_FAIL=1 REF_FORBIDDEN=1"
landing 7
assert_has "or when it cannot tell, rather than reading an error as gone" "$OUT" "could not delete branch feature"

LAND_ENV="CHECKS=late"
landing 7
assert_eq "lands once a check that appeared after the first green is green too" "$RC" 0
assert_eq "watching again for it rather than merging on the first green" \
  "$(grep -c "pr checks 7 -R me/app --watch" "$R/gh.log")" "2"

LAND_ENV="HEAD_SHA="
landing 7
assert_eq "refuses when the head commit cannot be read" "$RC" 1
assert_no "rather than merging unpinned" "$LOG" "pr merge"

# Run again on a pull request already merged - a merge whose answer never came, a
# run killed after it - land merges nothing again. Mode A keeps no record of what
# it merged - no acceptance of the head is on the pull request - so it cannot
# accredit the merge as its own: 1, saying what it found, and never "nothing
# merged" - the pull request is merged (owner decision I-1, C'). Nothing is posted.
LAND_ENV="MAIN_STATE=MERGED"
landing 7
assert_eq "a pull request already merged is not merged again" "$RC" 1
assert_has "saying it was, as what and at which head" "$OUT" \
  "me/app#7 was already merged as $(git rev-parse HEAD | cut -c1-7) at abcdef0 - this run merged nothing, and land has no record that the merge was its own: no acceptance of abcdef0 by land is on the pull request - a land on CI evidence records none - so it cannot be accredited"
assert_no "never that nothing is merged" "$OUT" "nothing merged"
assert_no "and merges nothing" "$LOG" "pr merge"
assert_no "posting nothing" "$LOG" "-X POST"
assert_no "not even a comment" "$LOG" "pr comment"
LAND_ENV="MAIN_STATE=MERGED COMMENTS_FAIL=1"
landing 7
assert_eq "comments that cannot be read for an acceptance: still 1" "$RC" 1
assert_has "saying what was not checked" "$OUT" "this run merged nothing, and its comments could not be read for land's acceptance of it, so what merged was not checked - run land again to check it"
assert_no "posting nothing" "$LOG" "-X POST"
LAND_ENV="MAIN_STATE=MERGED CO_STATE=MERGED"
landing 7 me/site#3
assert_eq "with its companion merged too, still 1" "$RC" 1
assert_has "saying the companion's state" "$OUT" "me/site#3 was already merged - this run merged nothing"
assert_no "merging neither" "$LOG" "pr merge"
LAND_ENV="MAIN_STATE=MERGED CO_STATE=OPEN"
landing 7 me/site#3
assert_has "a companion left open is named, not merged" "$OUT" "me/site#3 was not merged - merge it by hand"
assert_no "by this run" "$LOG" "pr merge"
LAND_ENV="MAIN_STATE=CLOSED"
landing 7
assert_eq "a pull request closed without merging is refused" "$RC" 1
assert_has "saying so" "$OUT" "me/app#7 is closed without merging - nothing merged"
assert_no "merging nothing" "$LOG" "pr merge"
LAND_ENV="STATE_FAIL=1"
landing 7
assert_eq "a state that cannot be read is refused" "$RC" 1
assert_has "saying so, and that this run merged nothing" "$OUT" "could not read the state of me/app#7 - this run merged nothing; whether it is merged is not known"
assert_no "not that it is not open" "$OUT" "is not open"
assert_no "merging nothing" "$LOG" "pr merge"

# gh can answer a merge with an error after GitHub made it - a timeout, a dropped
# connection. An error is a refusal only once GitHub says the pull request is still
# open; merged at the pinned head, it is this merge; and a state that cannot be
# read is said as such - never "nothing merged", and never a second merge.
LAND_ENV="MERGE_LOST=1"
landing 7
assert_eq "a merge gh answered with an error, and GitHub made, lands" "$RC" 0
assert_has "saying it merged" "$OUT" "merged me/app#7"
assert_has "and how it knows" "$OUT" "gh answered the merge of me/app#7 with an error, and GitHub has it merged at abcdef0"
assert_no "not that GitHub refused it" "$OUT" "refused"
assert_no "nor that nothing merged" "$OUT" "nothing merged"
assert_eq "merging once" "$(grep -c "pr merge 7" "$R/gh.log")" "1"
landing 7 me/site#3
assert_eq "and then lands its companion" "$RC" 0
assert_has "merging it" "$OUT" "merged me/site#3"
LAND_ENV="CO_MERGE_LOST=1"
landing 7 me/site#3
assert_eq "a companion merge answered with an error, and made, lands" "$RC" 0
assert_has "saying so" "$OUT" "merged me/site#3"
assert_no "not that GitHub refused it" "$OUT" "refused"
LAND_ENV="CO_MERGE_LOST=1 LOST_STATE=unreadable"
landing 7 me/site#3
assert_eq "a companion whose outcome cannot be read is 4" "$RC" 4
assert_has "saying it cannot tell, on the fixed first line" "$OUT" "land: MERGE OUTCOME UNKNOWN: could not tell whether me/site#3 merged"
assert_has "how to read its state" "$OUT" "gh pr view 3 -R me/site --json state,headRefOid,mergeCommit"
assert_has "and that the first one merged" "$OUT" "me/app#7 merged and me/site#3 did not - merge it by hand; land run again never merges it"
assert_has "with the head it pinned" "$OUT" "pinned_head=abcdef0123456789"
assert_eq "merging it once" "$(grep -c "pr merge 3" "$R/gh.log")" "1"
LAND_ENV="CO_MERGE_LOST=1 LOST_HEAD=fedcba9876543210"
landing 7 me/site#3
assert_eq "a companion merged at a head this run did not pin is 1" "$RC" 1
assert_has "saying so" "$OUT" "me/app#7 merged, but me/site#3 is merged at another head than the one this run pinned"
LAND_ENV="MERGE_LOST=1 LOST_STATE=unreadable"
landing 7
assert_eq "a merge whose outcome cannot be read is 4 (I-1 (e))" "$RC" 4
assert_has "saying it cannot tell, on the fixed first line" "$OUT" "land: MERGE OUTCOME UNKNOWN: could not tell whether me/app#7 merged - gh answered the merge with an error, and its state could not be read or did not settle; this run did not retry"
assert_has "to read the state before anything else" "$OUT" "Read the state before anything else: gh pr view 7 -R me/app --json state,headRefOid,mergeCommit"
assert_has "what MERGED means on CI evidence: the pinned head tells, as a run again cannot accredit it" "$OUT" "MERGED: this run's pinned merge if headRefOid is abcdef0 - a run again cannot accredit it, as land keeps no record on CI evidence"
assert_no "not that a run again checks it" "$OUT" "run land again, which checks what merged"
assert_has "and what OPEN or CLOSED means" "$OUT" "OPEN or CLOSED: it did not merge - a refusal, and land may run again"
assert_has "the facts: the pull request" "$OUT" "pull_request=7"
assert_has "the head it pinned" "$OUT" "pinned_head=abcdef0123456789"
assert_has "the base" "$OUT" "base=master"
assert_no "never that nothing merged" "$OUT" "nothing merged"
assert_no "nor that it landed" "$OUT" "LANDED"
assert_no "posting nothing" "$LOG" "-X POST"
assert_no "not even a comment" "$LOG" "pr comment"
assert_eq "and never retrying the merge" "$(grep -c "pr merge 7" "$R/gh.log")" "1"
landing 7 me/site#3
assert_eq "with a companion, still 4" "$RC" 4
assert_has "saying the companion is left to merge by hand" "$OUT" "; me/site#3 is left to merge by hand"
assert_no "which it does not merge" "$LOG" "pr merge 3"
LAND_ENV="MERGE_LOST=1 LOST_STATE=CLOSED"
landing 7
assert_eq "a merge refused with the pull request closed is 1" "$RC" 1
assert_has "saying so" "$OUT" "GitHub refused to merge me/app#7, and it is closed - nothing merged"
LAND_ENV="MERGE_LOST=1 LOST_HEAD=fedcba9876543210"
landing 7
assert_eq "merged at a head this run did not pin is 1: not accredited (I-1, C')" "$RC" 1
assert_has "saying which heads" "$OUT" "me/app#7 is merged at fedcba9, not at abcdef0, the head this run pinned"
assert_no "never that it merged" "$OUT" "merged me/app#7"
assert_no "nor that nothing merged" "$OUT" "nothing merged"
LAND_ENV="MERGE_LOST=1 LOST_HEAD=unreadable"
landing 7 me/site#3
assert_eq "merged at a head that cannot be read is 1: not accredited (I-1, C')" "$RC" 1
assert_has "saying the head could not be read" "$OUT" "me/app#7 is merged, but its head could not be read - whether it is this run's pinned merge of abcdef0 is not known"
assert_no "not that it is another head" "$OUT" "not at abcdef0"
assert_no "nor that nothing merged" "$OUT" "nothing merged"
assert_no "nor the companion merged" "$LOG" "pr merge 3"
LAND_ENV="CO_MERGE_LOST=1 LOST_HEAD=unreadable"
landing 7 me/site#3
assert_eq "a companion merged at a head that cannot be read is 1" "$RC" 1
assert_has "saying so" "$OUT" "me/app#7 merged, but me/site#3 is merged at a head that could not be read"
# Two reads that disagree are no state: a read right after the write may lag.
LAND_ENV="MERGE_LOST=1 LOST_STATE=flip"
landing 7
assert_eq "a state that changes between two reads is not taken: 4" "$RC" 4
assert_has "saying it cannot tell" "$OUT" "MERGE OUTCOME UNKNOWN: could not tell whether me/app#7 merged"
assert_eq "and never retrying the merge on it" "$(grep -c "pr merge 7" "$R/gh.log")" "1"

LAND_ENV="CO_STATE=CLOSED"
landing 7 me/site#3
assert_eq "refuses when the companion is not open" "$RC" 1
assert_no "before merging either of them" "$LOG" "pr merge"
assert_has "saying it is closed" "$OUT" "me/site#3 is closed without merging - nothing merged"
LAND_ENV="CO_STATE=MERGED"
landing 7 me/site#3
assert_eq "refuses when the companion is already merged" "$RC" 1
assert_has "saying so, and the way out" "$OUT" "me/site#3 is already merged - nothing merged; land me/app#7 without it"
assert_no "merging neither" "$LOG" "pr merge"

LAND_ENV="MAIN_MERGEABLE=CONFLICTING"
landing 7
assert_eq "refuses a pull request that conflicts with its base" "$RC" 1
assert_has "and says what to do about it" "$OUT" "bring the base branch into it first"
# A conflicting pull request gets no CI run, so waiting for one would wait forever.
assert_no "without waiting for a CI that will never run" "$LOG" "pr checks 7"
assert_no "and merges nothing" "$LOG" "pr merge"

LAND_ENV="MAIN_MERGEABLE=UNKNOWN"
landing 7
assert_eq "refuses when GitHub never settles whether it merges" "$RC" 1
assert_no "and merges nothing then either" "$LOG" "pr merge"

LAND_ENV="CHECKS=fail"
landing 7
assert_eq "refuses on red CI" "$RC" 1
assert_no "deleting no branch either" "$LOG" "api -X DELETE"
assert_has "saying nothing was merged" "$OUT" "CI is not green on me/app#7 - nothing merged"
assert_no "and merging nothing" "$LOG" "pr merge"

LAND_ENV="CHECKS=none"
landing 7
assert_eq "refuses a pull request that never gets checks" "$RC" 1
assert_no "rather than merging it untested" "$LOG" "pr merge"
# Told apart from red CI: "not green" sent agents looking for a failure on a
# documentation pull request whose checks were never going to come.
assert_has "saying no checks appeared" "$OUT" "no checks appeared on me/app#7 in two minutes - nothing merged"
assert_has "and where the paths CI skips belong" "$OUT" "HARNESS_LAND_NO_CI"
assert_no "not that CI is red" "$OUT" "CI is not green"

LAND_ENV="CHECKS=pending"
landing 7
assert_eq "refuses checks that are still pending when the watch gives up" "$RC" 1

# gh counts a check that was cancelled - which is how a job its workflow's
# timeout-minutes killed is reported - as neither a failure nor a success, so both
# the watch and the plain read exit 0 with nothing that passed. Only the buckets
# say what happened, and land reads them before it trusts either exit status.
LAND_ENV='CHECKS=pass CHECKS_JSON=[{"name":"ci","bucket":"cancel"}]'
landing 7
assert_eq "refuses a pull request whose only check was cancelled" "$RC" 1
assert_has "naming the check and what it ended as" "$OUT" "ci (cancel)"
assert_has "and saying it is not green" "$OUT" "CI is not green on me/app#7"
assert_no "merging nothing" "$LOG" "pr merge"
# GitHub itself treats a skipped required check as satisfied, so land does too.
LAND_ENV='CHECKS=pass CHECKS_JSON=[{"name":"ci","bucket":"pass"},{"name":"docs","bucket":"skipping"}]'
landing 7
assert_eq "lands when a check ended skipped" "$RC" 0
assert_has "and merges the head it waited for" "$LOG" "pr merge 7 -R me/app --merge"
LAND_ENV="CHECKS=pass CHECKS_JSON=not-json"
landing 7
assert_eq "refuses when the checks cannot be parsed" "$RC" 1
assert_has "saying the read is the reason" "$OUT" "could not read the checks of me/app#7 - nothing merged"
assert_no "rather than reading a silence as green" "$LOG" "pr merge"
LAND_ENV="CHECKS=pass CHECKS_JSON_FAIL=1"
landing 7
assert_eq "and when reading them fails altogether" "$RC" 1
assert_no "merging nothing there either" "$LOG" "pr merge"
# An empty answer is not green. The bucket read answers with a word instead of a
# blank line for each case precisely so that a list that came back empty - or a read
# that succeeded and said nothing at all - cannot be mistaken for the all-green one.
LAND_ENV="CHECKS=pass CHECKS_JSON=[]"
landing 7
assert_eq "refuses an empty list of checks" "$RC" 1
assert_has "rather than reading it as green" "$OUT" "CI is not green on me/app#7 - no check was listed"
assert_no "and merges nothing on it" "$LOG" "pr merge"
LAND_ENV="CHECKS=pass CHECKS_JSON_NOTHING=1"
landing 7
assert_eq "and an answer that holds nothing at all" "$RC" 1
assert_no "merging nothing there either" "$LOG" "pr merge"
# gh 2.50.0 is where --json arrived on pr checks, and Ubuntu 24.04 ships gh 2.45.
# Without it the buckets cannot be read at all, so the refusal comes at the start of
# the merge path: waiting for every check first and updating the branch - a write -
# before failing late would leave a head nobody asked for.
LAND_ENV="GH_OLD_GH=1"
landing 7
assert_eq "refuses a gh too old to read the buckets" "$RC" 1
assert_has "naming the version it needs" "$OUT" \
  "land needs gh 2.50.0 or newer (gh pr checks --json) - nothing merged"
assert_no "before waiting on the checks" "$LOG" "pr checks 7"
assert_no "before updating the branch" "$LOG" "update-branch"
assert_no "and before merging anything" "$LOG" "pr merge"
# A check that is still pending is not green yet, and not a refusal either: the loop
# looks again, as it does for a workflow that registers a check late.
LAND_ENV='CHECKS=pass CHECKS_JSON=[{"name":"slow","bucket":"pending"}]'
landing 7
assert_eq "keeps waiting while a check is still pending" "$RC" 1
assert_has "rather than merging on a pending check" "$OUT" "kept appearing"
assert_no "and merges nothing" "$LOG" "pr merge"
assert_eq "looking again for it, as before" "$(grep -c "pr checks 7 -R me/app --watch" "$R/gh.log")" "5"

LAND_ENV="HEAD_MOVED=1"
landing 7
assert_eq "refuses when the head moved after the checks passed" "$RC" 1
assert_has "and says nothing was merged" "$OUT" "nothing merged"

LAND_ENV=""
landing 7 me/site#3
assert_eq "lands the companion after the pull request" "$RC" 0
assert_no "saying nothing about a method it shares" "$OUT" "will merge with"
assert_has "pinned to the head it had when land started" "$LOG" \
  "pr merge 3 -R me/site --merge --match-head-commit abcdef0123456789"
main_at=$(grep -n "pr merge 7 " "$R/gh.log" | cut -d: -f1)
co_at=$(grep -n "pr merge 3 -R me/site" "$R/gh.log" | cut -d: -f1)
assert_eq "in that order" "$([ -n "$main_at" ] && [ -n "$co_at" ] && [ "$main_at" -lt "$co_at" ] && echo yes)" "yes"

# The companion's repository decides how it merges: a documentation site that keeps
# a linear history refuses the merge commit this project lands with.
LAND_ENV="CO_RULED=squash"
landing 7 me/site#3
assert_eq "lands a companion whose rules refuse a merge commit" "$RC" 0
assert_has "with a method its rules take" "$LOG" "pr merge 3 -R me/site --squash --match-head-commit abcdef0123456789"
assert_has "while the pull request keeps the project's own" "$LOG" "pr merge 7 -R me/app --merge"
assert_has "and says which method the companion gets" "$OUT" "me/site does not take merge - me/site#3 will merge with squash"
LAND_ENV="CO_ALLOWED=squash"
landing 7 me/site#3
assert_has "and a method its repository allows" "$LOG" "pr merge 3 -R me/site --squash"
echo 'HARNESS_LAND_METHOD=rebase' >> scripts/harness/config.sh
LAND_ENV="CO_ALLOWED=merge"
landing 7 me/site#3
assert_has "falling back to merge when that is all it takes" "$LOG" "pr merge 3 -R me/site --merge"
LAND_ENV=""
landing 7 me/site#3
assert_has "and taking the project's method when it can" "$LOG" "pr merge 3 -R me/site --rebase"
sed -i.bak '/HARNESS_LAND_METHOD/d' scripts/harness/config.sh
LAND_ENV="CO_RULES_FAIL=1"
landing 7 me/site#3
assert_eq "reads rules it cannot get as no rules" "$RC" 0
assert_has "and merges with the project's method" "$LOG" "pr merge 3 -R me/site --merge"
LAND_ENV="CO_ALLOWED=merge CO_RULED=squash"
landing 7 me/site#3
assert_eq "refuses a companion no method can merge" "$RC" 1
assert_has "saying so" "$OUT" "me/site takes none of merge, squash or rebase"
assert_no "before merging either of them" "$LOG" "pr merge"
LAND_ENV="CO_REPO_FAIL=1"
landing 7 me/site#3
assert_eq "refuses when it cannot read how the companion merges" "$RC" 1
assert_no "before merging either of them, too" "$LOG" "pr merge"
LAND_ENV="CO_MERGE_FAIL=1"
landing 7 me/site#3
assert_eq "stops when GitHub refuses the companion" "$RC" 1
assert_has "saying which half merged" "$OUT" "me/app#7 merged, but GitHub refused to merge me/site#3"
assert_no "without guessing why" "$OUT" "a push to it"

LAND_ENV="CO_MERGEABLE=CONFLICTING"
landing 7 me/site#3
assert_eq "stops when the companion conflicts" "$RC" 1
assert_has "saying the first one merged and the second did not" "$OUT" "me/app#7 merged, but me/site#3 does not merge cleanly"
assert_no "and leaving the companion alone" "$LOG" "pr merge 3"

# The paths CI ignores are the project's to name: without them, every pull request
# waits for checks, and a docs-only one would wait for checks that never come.
# The patterns are GitHub's paths-ignore syntax, not the shell's: ** crosses a
# directory and * does not. Read the shell's way, *.md would skip the wait for a
# src/README.md that GitHub does run CI for.
echo 'HARNESS_LAND_NO_CI="docs/** *.md"' >> scripts/harness/config.sh
LAND_ENV="CHECKS=none FILES=docs/guide/a.md,README.md"
landing 7
assert_eq "lands a pull request that only touches paths CI does not run on" "$RC" 0
assert_no "without waiting for checks it will never get" "$LOG" "pr checks 7"
assert_has "and says why" "$OUT" "no checks to wait for"
LAND_ENV="CHECKS=none FILES=docs/a.md,src/b.ts"
landing 7
assert_eq "but one file outside them is enough to wait for CI" "$RC" 1
assert_no "and not to merge without it" "$LOG" "pr merge"
LAND_ENV="CHECKS=none FILES=src/README.md"
landing 7
assert_eq "a single * does not cross a directory, as in GitHub's paths-ignore" "$RC" 1
assert_no "so that file waits for CI" "$LOG" "pr merge"
LAND_ENV="CHECKS=none FILES_FAIL=1"
landing 7
assert_eq "refuses when the files cannot be listed" "$RC" 1
assert_has "saying so" "$OUT" "could not list the files of me/app#7"
assert_no "instead of reading the silence as nothing CI runs on" "$LOG" "pr merge"
LAND_ENV="CHECKS=none FILES="
landing 7
assert_eq "an empty file list waits for CI like any other" "$RC" 1
assert_no "and merges nothing without it" "$LOG" "pr merge"
touch README.md docs.md
LAND_ENV="CHECKS=none FILES=other.md"
landing 7
assert_eq "the patterns are not expanded against the working tree" "$RC" 0
# A rename counts by both names, as it does for the owner's paths: moving a file out
# of a path CI runs on still changes that path, and GitHub lists the old name only
# as previous_filename.
LAND_ENV="CHECKS=none FILES=docs/moved.md PREV=src/b.ts"
landing 7
assert_eq "a rename out of a path CI runs on needs its CI" "$RC" 1
assert_no "rather than merging on the strength of where it landed" "$LOG" "pr merge"
# An update is a new head, and the only thing that verifies a new head is CI. With
# no check to wait for, the update would merge the base's commits combined with this
# branch's - a tree neither side's checks ran on.
LAND_ENV="BEHIND=start CHECKS=none FILES=docs/a.md"
landing 7
assert_eq "refuses to update a branch whose new head no CI would verify" "$RC" 1
assert_has "saying what to do instead" "$OUT" "bring it up to date locally, verify, push, and land again"
assert_no "before making the new head" "$LOG" "update-branch"
assert_no "and merging nothing" "$LOG" "pr merge"
LAND_ENV="BEHIND=start CHECKS=pass FILES=src/b.ts"
landing 7
assert_eq "still updates one whose new head will get its checks" "$RC" 0
assert_has "bringing it up to date" "$LOG" "pulls/7/update-branch"
assert_has "and merging exactly the head that update produced" "$LOG" "--match-head-commit 1234567890abcde1"
for bad in '[' 'a\\' 'docs/[a].md'; do
  sed -i.bak '/HARNESS_LAND_NO_CI/d' scripts/harness/config.sh
  echo "HARNESS_LAND_NO_CI='$bad'" >> scripts/harness/config.sh
  LAND_ENV="CHECKS=none FILES=src/a.ts"
  landing 7
  assert_eq "refuses a pattern that cannot be read: $bad" "$RC" 1
  assert_no "instead of reading it as nothing CI runs on: $bad" "$LOG" "pr merge"
  case $bad in *'['*) assert_has "saying who names it: $bad" "$OUT" "'norma doctor' names it" ;; esac
done
echo 'HARNESS_LAND_NO_CI="docs/** !docs/api/**"' >> scripts/harness/config.sh
LAND_ENV=""
landing 7
assert_eq "refuses a negation it cannot honour" "$RC" 2
assert_no "before asking GitHub anything" "$LOG" "pr "
sed -i.bak '/HARNESS_LAND_NO_CI/d' scripts/harness/config.sh

# The branch being merged cannot loosen how it is merged. config.sh is read from
# the default branch as origin has it, as --landing reads who may merge: read from
# the working tree, a branch could add ** here and skip its own CI.
landing 7
echo 'HARNESS_LAND_NO_CI="**"' >> scripts/harness/config.sh
LAND_ENV="CHECKS=none FILES=src/a.ts" BRANCH_ONLY=1
landing 7
assert_eq "a branch that marks every path as CI-free still waits for CI" "$RC" 1
assert_no "and merges nothing without it" "$LOG" "pr merge"
echo 'HARNESS_LAND_METHOD=fast-forward' >> scripts/harness/config.sh
LAND_ENV=""
landing 7
assert_eq "a method set only on the branch does not reach land either" "$RC" 0
assert_has "which merges the way the default branch says" "$LOG" "pr merge 7 -R me/app --merge "
git symbolic-ref -d refs/remotes/origin/HEAD
git update-ref -d refs/remotes/origin/master
sed -i.bak '/HARNESS_LAND_METHOD/d' scripts/harness/config.sh
echo 'HARNESS_LAND_METHOD=squash' >> scripts/harness/config.sh
landing 7
assert_eq "with no default branch on origin it still lands" "$RC" 0
assert_has "with the defaults, not the working tree's config" "$LOG" "pr merge 7 -R me/app --merge "
assert_has "and says so" "$OUT" "landing with the defaults"
assert_has "naming how to give origin a default branch" "$OUT" "git remote set-head origin -a"
BRANCH_ONLY=
git checkout -q scripts/harness/config.sh

# Under Landing: agent the change, not its author, says whether an agent may land
# it. The harness's own paths, the project's HARNESS_LAND_OWNER_PATHS, and a floor
# guard that finds the bar lowered - or cannot look - make it the owner's.
mkdir -p docs/harness
printf '# Loop\n\n### Landing\n\nLanding: agent\n' > docs/harness/mandatory-steps.md
printf '#!/bin/sh\necho "floor stub $*"\nexit ${FLOOR_RC:-0}\n' > scripts/harness/verify
chmod +x scripts/harness/verify
git add docs/harness/mandatory-steps.md scripts/harness/verify
LAND_ENV="HEAD_SHA=local"
landing 7
assert_eq "an agent lands a pull request with nothing of the owner's in it" "$RC" 0
assert_has "once the floor guard looked at it" "$OUT" "floor stub --floor"
# A default branch whose config.sh cannot be read, or fails when evaluated, says
# nothing about the review it requires or the paths it keeps for the owner: the
# defaults require neither, so only the owner lands.
cp scripts/harness/config.sh "$R/config.keep"
git rm -q scripts/harness/config.sh
git commit -qm noconf --no-verify
git update-ref refs/remotes/origin/master HEAD
BRANCH_ONLY=1
landing 7
assert_eq "with no config.sh on the default branch an agent does not land" "$RC" 1
assert_has "saying why" "$OUT" "is the owner's to land: the settings in scripts/harness/config.sh on the default branch could not be read"
assert_no "merging nothing" "$LOG" "pr merge"
landing --owner 7
assert_eq "the owner lands it, with the defaults" "$RC" 0
BRANCH_ONLY=
for bad in 'false' 'echo "$UNSET_IN_CONFIG"' 'HARNESS_LAND_REVIEW=$('; do
  cp "$R/config.keep" scripts/harness/config.sh
  printf '%s\n' "$bad" >> scripts/harness/config.sh
  landing 7
  assert_eq "a config.sh that fails when evaluated is the owner's: $bad" "$RC" 1
  assert_has "saying so: $bad" "$OUT" "fails when evaluated, so its settings are not known"
  assert_no "merging nothing: $bad" "$LOG" "pr merge"
done
cp "$R/config.keep" scripts/harness/config.sh
landing 7
assert_eq "a config.sh read whole lands as before" "$RC" 0
assert_no "with no doubt said" "$OUT" "settings are not known"
LAND_ENV="HEAD_SHA=local FILES=src/ci.yml PREV=.github/workflows/ci.yml"
landing 7
assert_eq "a file renamed out of an owner path is the owner's" "$RC" 1
assert_has "by its old name" "$OUT" "it touches .github/workflows/ci.yml"
LAND_ENV="HEAD_SHA=local FILES=.GitHub/workflows/ci.yml"
landing 7
assert_eq "an owner path in another case is the owner's: a macOS checkout is case-insensitive" "$RC" 1
LAND_ENV="HEAD_SHA=local CHANGED_FILES=3000"
landing 7
assert_eq "so is a pull request with more files than GitHub lists" "$RC" 1
assert_has "saying so" "$OUT" "it changes 3000 files, more than GitHub lists"
LAND_ENV="HEAD_SHA=local CHANGED_FILES=x"
landing 7
assert_eq "and one whose file count cannot be read" "$RC" 1
LAND_ENV="HEAD_SHA=local CO_FILES=.github/workflows/deploy.yml"
landing 7 me/site#3
assert_eq "a companion touching the harness's paths is the owner's" "$RC" 1
assert_has "named as the one that is" "$OUT" "me/site#3 is the owner's to land: it touches .github/workflows/deploy.yml"
assert_no "and nothing merged, the first one included" "$LOG" "pr merge"
LAND_ENV="HEAD_SHA=local"
landing 7 me/site#3
assert_eq "a clean one lands with it" "$RC" 0
LAND_ENV="HEAD_SHA=local BEHIND=start"
landing 7
assert_eq "an agent lands a checked pull request brought up to date" "$RC" 0
assert_has "pinned to the update" "$LOG" "--match-head-commit 1234567890abcde1"
LAND_ENV="HEAD_SHA=local BEHIND=start UPDATE_PARENTS=0000000000000000,0123456789fedcba"
landing 7
assert_eq "but not a head that moved beyond the update" "$RC" 1
assert_has "saying so" "$OUT" "moved beyond its update"
assert_no "and merging nothing" "$LOG" "pr merge"
# The owner steps into a pull request with a comment whose first line starts
# "Owner review" - their own habit, kept as it was. It holds the pull request
# whatever its verdict, ACCEPT included: a comment can take a merge away from an
# agent, never grant one. The agents write with the same account, and their own
# headers about the owner hold nothing.
# The fake gh runs land's own --jq over these, as gh does: each line of a file is
# one comment's body, from the repository's owner unless a second argument says.
command -v jq >/dev/null || { echo "test/run.sh needs jq: the Owner review tests run land's own --jq" >&2; exit 1; }
CMT=$(mktemp -d)
comments() { jq -Rn --arg a "${2:-OWNER}" '[inputs | {author_association: $a, body: .}]' > "$CMT/$1"; }
printf '%s\n' '**Owner review — ACCEPT (commit `4160fb8`).**' | comments accept
printf '%s\n' '**Owner review — ACCEPT_WITH_CHANGES, blocking=1 (SEC1, head `1b3bc75`).**' | comments changes COLLABORATOR
printf '%s\n' '**Owner review — ACCEPT**' | comments stranger NONE
printf '%s\n' 'Owner review: keep this one' | comments h1
printf '%s\n' '**Owner Review — ACCEPT**' | comments h2
printf '%s\n' '## OWNER REVIEW' | comments h3
printf '%s\n' '- __Owner review__ hold it' | comments h4
printf '\302\240**Owner review**\n' | comments h5
printf '\357\273\277Owner review\n' | comments h6
printf '%s\n' '{"author_association": "MEMBER", "body": "\r\n\n   **Owner review — REJECT**\r\nwhy"}' \
  | jq -s . > "$CMT/h7"
printf '%s\n' '**STOP OWNER — review budget exhausted (not merged).**' \
  '**OWNER BLOCKER (OD-15). Not merging.**' "## HOST3 — answer to the owner's review (B1, B2)" \
  '**Bloqueo de la revisión del owner corregido — head `e298c770`.**' \
  "**The owner's final decisions applied** (commit 18bea127)." \
  '> 🤖 **Agent comment** (Claude Code) - written for me, not by me' \
  'Re: Owner review' 'the owners review it later' | comments agents
printf '%s\n' '{"author_association": "OWNER", "body": null}' \
  '{"author_association": "OWNER", "body": "Thanks\n**Owner review — ACCEPT**"}' \
  | jq -s --slurpfile a "$CMT/agents" --slurpfile s "$CMT/stranger" '. + $a[0] + $s[0]' > "$CMT/quiet"
LAND_ENV="HEAD_SHA=local OWNER_COMMENTS=$CMT/accept"
landing 7
assert_eq "an Owner review comment makes the pull request the owner's" "$RC" 1
assert_has "saying so" "$OUT" "me/app#7 is the owner's to land: an Owner review is on it"
assert_has "naming the command the owner lands it with" "$OUT" "scripts/harness/land --owner 7"
assert_no "merging nothing" "$LOG" "pr merge"
assert_no "before waiting for CI" "$LOG" "pr checks 7"
landing --owner 7
assert_eq "the owner lands it with --owner" "$RC" 0
LAND_ENV="HEAD_SHA=local OWNER_COMMENTS=$CMT/changes"
landing 7
assert_eq "whatever the verdict says" "$RC" 1
for h in h1 h2 h3 h4 h5 h6 h7; do
  LAND_ENV="HEAD_SHA=local OWNER_COMMENTS=$CMT/$h"
  landing 7
  assert_eq "in any case, after any markup or blank line: $h" "$RC" 1
done
LAND_ENV="HEAD_SHA=local OWNER_REVIEWS=$CMT/changes"
landing 7
assert_eq "in a review's body as in a comment" "$RC" 1
LAND_ENV="HEAD_SHA=local OWNER_COMMENTS=$CMT/quiet OWNER_REVIEWS=$CMT/quiet"
landing 7
assert_eq "the agents' own lines about the owner hold nothing, nor a stranger's, nor a later line" "$RC" 0
LAND_ENV="HEAD_SHA=local OWNER_LATE=$CMT/accept"
landing 7
assert_eq "an Owner review posted while land waited stops the merge" "$RC" 1
assert_has "read again after the wait" "$LOG" "pr checks 7 -R me/app --watch"
assert_has "saying so" "$OUT" "an Owner review is on it - nothing merged"
assert_no "with nothing merged" "$LOG" "pr merge"
LAND_ENV="HEAD_SHA=local OWNER_LATE=$CMT/accept OWNER_LATE_FROM=3 BEHIND=late"
landing 7
assert_eq "and so does one that arrives while land brings it up to date" "$RC" 1
assert_has "read again before the merge of the updated head" "$LOG" "pulls/7/update-branch"
assert_no "merging nothing then either" "$LOG" "pr merge 7 -R me/app --merge --match-head-commit 1234567890abcde1"
LAND_ENV="HEAD_SHA=local COMMENTS_FAIL=1"
landing 7
assert_eq "comments that cannot be read are the owner's" "$RC" 1
assert_has "saying so" "$OUT" "its comments could not be read"
LAND_ENV="HEAD_SHA=local REVIEWS_FAIL=1"
landing 7
assert_eq "and so are reviews that cannot be read" "$RC" 1
assert_has "saying so" "$OUT" "its reviews could not be read"
LAND_ENV="HEAD_SHA=local"
landing 7 me/site#3
assert_eq "a pull request without one lands" "$RC" 0
assert_has "having read every page of its comments" "$LOG" "api --paginate repos/me/app/issues/7/comments?per_page=100"
assert_has "and of its reviews" "$LOG" "api --paginate repos/me/app/pulls/7/reviews?per_page=100"
assert_no "and not the companion's, which it does not read" "$LOG" "repos/me/site/issues"
# and what tells an agent what to do or what it may reach: its instructions, its
# settings, its MCP servers - for every agent the harness runs with
for f in scripts/harness/verify .githooks/pre-commit docs/harness/mandatory-steps.md \
  .agents/skills/run-task/SKILL.md .agents/rules.md .github/workflows/ci.yml \
  .claude/settings.json AGENTS.md CLAUDE.md packages/app/CLAUDE.md .mcp.json \
  .codex/config.toml .opencode/agent/review.md opencode.json opencode.jsonc \
  .pi/settings.json .cursor/mcp.json .vscode/mcp.json AGENTS.override.md \
  CLAUDE.local.md packages/app/.mcp.json packages/app/.claude/settings.json \
  packages/app/.agents/skills/x/SKILL.md packages/app/.codex/config.toml \
  GEMINI.md packages/app/GEMINI.md .cursor/rules/style.mdc .github/copilot-instructions.md; do
  LAND_ENV="HEAD_SHA=local FILES=src/a.ts,$f"
  landing 7
  assert_eq "refuses an agent a pull request touching $f" "$RC" 1
  assert_has "saying it is the owner's: $f" "$OUT" "me/app#7 is the owner's to land: it touches $f, an owner path"
  assert_no "and merging nothing: $f" "$LOG" "pr merge"
done
assert_has "naming the command the owner lands it with" "$OUT" "scripts/harness/land --owner 7"
for f in src/agents.ts docs/CLAUDE.md.txt .vscode/settings.json; do
  LAND_ENV="HEAD_SHA=local FILES=$f"
  landing 7
  assert_eq "a name that only resembles one is the agent's: $f" "$RC" 0
done
LAND_ENV="HEAD_SHA=local FILES=.github/workflows/ci.yml"
landing --owner 7
assert_eq "which lands it" "$RC" 0
assert_has "merged" "$LOG" "pr merge 7 -R me/app --merge"
landing --owner 7 me/site#3
assert_eq "with its companion" "$RC" 0
LAND_ENV="HEAD_SHA=local FILES=.github/workflows/ci.yml"
landing 7 me/site#3
assert_has "and the command it names keeps the companion" "$OUT" "scripts/harness/land --owner 7 me/site#3"
echo 'HARNESS_LAND_OWNER_PATHS="db/migrations/** *.sql"' >> scripts/harness/config.sh
LAND_ENV="HEAD_SHA=local FILES=src/a.ts,db/migrations/0042/users.rb"
landing 7
assert_eq "a path in HARNESS_LAND_OWNER_PATHS is the owner's too" "$RC" 1
assert_has "and named" "$OUT" "it touches db/migrations/0042/users.rb"
LAND_ENV="HEAD_SHA=local FILES=schema.sql"
landing 7
assert_eq "read in GitHub's syntax" "$RC" 1
LAND_ENV="HEAD_SHA=local FILES=src/schema.sql"
landing 7
assert_eq "where a single * does not cross a directory" "$RC" 0
LAND_ENV="HEAD_SHA=local FILES=.github/workflows/ci.yml"
landing 7
assert_eq "and the project's list adds to the harness's, never replaces it" "$RC" 1
sed -i.bak '/HARNESS_LAND_OWNER_PATHS/d' scripts/harness/config.sh
echo "HARNESS_LAND_OWNER_PATHS='['" >> scripts/harness/config.sh
LAND_ENV="HEAD_SHA=local"
landing 7
assert_eq "a pattern that cannot be read is the owner's" "$RC" 1
assert_has "saying which setting" "$OUT" "HARNESS_LAND_OWNER_PATHS holds a pattern that cannot be read"
sed -i.bak '/HARNESS_LAND_OWNER_PATHS/d' scripts/harness/config.sh
echo "HARNESS_LAND_OWNER_PATHS='app/[slug]/page.tsx'" >> scripts/harness/config.sh
landing 7
assert_eq "A5: a literal [slug] in HARNESS_LAND_OWNER_PATHS is the owner's, not a pattern that matches nothing" "$RC" 1
assert_has "A5: saying which setting" "$OUT" "HARNESS_LAND_OWNER_PATHS holds a pattern that cannot be read"
sed -i.bak '/HARNESS_LAND_OWNER_PATHS/d' scripts/harness/config.sh
echo 'HARNESS_LAND_OWNER_PATHS="db/** !db/seeds/**"' >> scripts/harness/config.sh
landing 7
assert_eq "refuses a negation in HARNESS_LAND_OWNER_PATHS" "$RC" 2
assert_no "before asking GitHub anything" "$LOG" "pr "
sed -i.bak '/HARNESS_LAND_OWNER_PATHS/d' scripts/harness/config.sh
# HARNESS_LAND_FIXED_PATHS=agent is the owner's standing word that the agent lands
# the harness's own paths too; the project's list and the floor still hold.
echo 'HARNESS_LAND_FIXED_PATHS=agent' >> scripts/harness/config.sh
for f in AGENTS.md packages/app/CLAUDE.md .githooks/pre-commit \
  docs/harness/mandatory-steps.md .agents/skills/run-task/SKILL.md .claude/settings.json .mcp.json; do
  LAND_ENV="HEAD_SHA=local FILES=src/a.ts,$f"
  landing 7
  assert_eq "with HARNESS_LAND_FIXED_PATHS=agent an agent lands $f" "$RC" 0
done
LAND_ENV="HEAD_SHA=local FILES=AGENTS.md,scripts/harness/verify"
landing 7
assert_eq "but not scripts/harness/: the floor guard land runs is the branch's own" "$RC" 1
assert_has "naming it" "$OUT" "it touches scripts/harness/verify, an owner path"
LAND_ENV="HEAD_SHA=local FILES=AGENTS.md,.github/workflows/ci.yml"
landing 7
assert_eq "nor .github/workflows/: the CI land waits for is the branch's own" "$RC" 1
assert_has "naming it" "$OUT" "it touches .github/workflows/ci.yml, an owner path"
assert_no "and merging nothing" "$LOG" "pr merge"
echo 'HARNESS_LAND_OWNER_PATHS="db/**"' >> scripts/harness/config.sh
LAND_ENV="HEAD_SHA=local FILES=AGENTS.md,db/schema.rb"
landing 7
assert_eq "but not a path in HARNESS_LAND_OWNER_PATHS" "$RC" 1
assert_has "naming it" "$OUT" "it touches db/schema.rb, an owner path"
sed -i.bak '/HARNESS_LAND_OWNER_PATHS/d' scripts/harness/config.sh
LAND_ENV="HEAD_SHA=local FILES=AGENTS.md FLOOR_RC=1"
landing 7
assert_eq "nor a pull request whose floor guard finds the bar lowered" "$RC" 1
assert_has "saying so" "$OUT" "the floor guard found the bar lowered"
LAND_ENV="HEAD_SHA=local FILES=AGENTS.md CO_FILES=.github/workflows/deploy.yml"
landing 7 me/site#3
assert_eq "nor a companion touching the harness's paths" "$RC" 1
assert_has "named as the one that is" "$OUT" "me/site#3 is the owner's to land: it touches .github/workflows/deploy.yml"
assert_no "and nothing merged" "$LOG" "pr merge"
sed -i.bak '/HARNESS_LAND_FIXED_PATHS/d' scripts/harness/config.sh
echo 'HARNESS_LAND_FIXED_PATHS=yes' >> scripts/harness/config.sh
landing 7
assert_eq "refuses a HARNESS_LAND_FIXED_PATHS that is not agent or all" "$RC" 2
assert_has "saying what it takes" "$OUT" "HARNESS_LAND_FIXED_PATHS must be agent, all or unset"
assert_no "before asking GitHub anything" "$LOG" "pr "
sed -i.bak '/HARNESS_LAND_FIXED_PATHS/d' scripts/harness/config.sh
# HARNESS_LAND_FIXED_PATHS=all hands .github/workflows/ over too: the owner's word
# that the CI a branch is judged by may be the branch's own. scripts/harness/, the
# project's list and the floor still hold.
echo 'HARNESS_LAND_FIXED_PATHS=all' >> scripts/harness/config.sh
LAND_ENV="HEAD_SHA=local FILES=AGENTS.md,.github/workflows/ci.yml"
landing 7
assert_eq "with HARNESS_LAND_FIXED_PATHS=all an agent lands .github/workflows/ too" "$RC" 0
LAND_ENV="HEAD_SHA=local FILES=.github/workflows/ci.yml,scripts/harness/config.sh"
landing 7
assert_eq "but not scripts/harness/" "$RC" 1
assert_has "naming it" "$OUT" "it touches scripts/harness/config.sh, an owner path"
echo 'HARNESS_LAND_OWNER_PATHS=".github/workflows/deploy.yml"' >> scripts/harness/config.sh
LAND_ENV="HEAD_SHA=local FILES=.github/workflows/deploy.yml"
landing 7
assert_eq "nor a workflow the project lists in HARNESS_LAND_OWNER_PATHS" "$RC" 1
sed -i.bak '/HARNESS_LAND_OWNER_PATHS/d' scripts/harness/config.sh
LAND_ENV="HEAD_SHA=local FILES=.github/workflows/ci.yml FLOOR_RC=1"
landing 7
assert_eq "nor one whose floor guard finds the bar lowered" "$RC" 1
sed -i.bak '/HARNESS_LAND_FIXED_PATHS/d' scripts/harness/config.sh
# A norma upgrade sets no bar of its own: every file it touches under
# scripts/harness/ is, byte for byte, the one the norma installed here vendors
# there. Then scripts/harness/ is the agent's; anything else keeps it the owner's.
NH=$(mktemp -d)
mkdir -p "$NH/core"
cp scripts/harness/verify "$NH/core/verify"
cp scripts/harness/land "$NH/core/land"
printf '#!/bin/sh\n' > "$NH/core/run"
printf '9.9.9\n' > "$NH/VERSION"
cp "$NH/core/run" scripts/harness/run
cp "$NH/VERSION" scripts/harness/VERSION
git add scripts/harness/run scripts/harness/land scripts/harness/VERSION && git commit -qm upgrade --no-verify
echo 'HARNESS_LAND_FIXED_PATHS=agent' >> scripts/harness/config.sh
UP=scripts/harness/verify,scripts/harness/run,scripts/harness/land,scripts/harness/VERSION,.githooks/pre-commit,AGENTS.md
LAND_ENV="HEAD_SHA=local NORMA_HOME_FAKE=$NH FILES=$UP"
landing 7
assert_eq "an agent lands a norma upgrade identical to the norma installed here" "$RC" 0
# A norma installed from a checkout of this same repository - norma landing its
# own change - vouches for nothing: its copy is the one under change.
NHW=$(mktemp -d)/home
git worktree add -q --detach "$NHW"
mkdir -p "$NHW/core"
cp "$NH/core/verify" "$NH/core/land" "$NH/core/run" "$NHW/core/"
cp "$NH/VERSION" "$NHW/VERSION"
LAND_ENV="HEAD_SHA=local NORMA_HOME_FAKE=$NHW FILES=$UP"
landing 7
assert_eq "not when the norma installed here is a worktree of the repository landing" "$RC" 1
assert_has "the upgrade's files stay the owner's" "$OUT" "it touches scripts/harness/verify, an owner path"
git worktree remove --force "$NHW"
rm -rf "${NHW%/home}"
LAND_ENV="HEAD_SHA=local FILES=$UP"
landing 7
assert_eq "not with no norma here to compare it with" "$RC" 1
assert_has "naming the file" "$OUT" "it touches scripts/harness/verify, an owner path"
printf '9.9.8\n' > "$NH/VERSION"
LAND_ENV="HEAD_SHA=local NORMA_HOME_FAKE=$NH FILES=$UP"
landing 7
assert_eq "nor when one file is not that norma's" "$RC" 1
printf '9.9.9\n' > "$NH/VERSION"
LAND_ENV="HEAD_SHA=local NORMA_HOME_FAKE=$NH FILES=$UP,scripts/harness/config.sh"
landing 7
assert_eq "nor when it touches a file norma does not vendor: config.sh is the project's" "$RC" 1
LAND_ENV="HEAD_SHA=local NORMA_HOME_FAKE=$NH FILES=scripts/harness/verify PREV=scripts/harness/gate"
landing 7
assert_eq "nor a rename into a vendored file" "$RC" 1
LAND_ENV="HEAD_SHA=local NORMA_HOME_FAKE=$NH FILES=scripts/harness/Verify"
landing 7
assert_eq "nor a vendored name in another case" "$RC" 1
LAND_ENV="HEAD_SHA=local NORMA_HOME_FAKE=$NH FILES=scripts/harness/VERSION"
git rm -q --cached scripts/harness/VERSION && git commit -qm drop --no-verify
landing 7
assert_eq "nor one that deletes a vendored file" "$RC" 1
git add scripts/harness/VERSION && git commit -qm back --no-verify
LAND_ENV="HEAD_SHA=local NORMA_HOME_FAKE=$NH FILES=$UP FLOOR_RC=1"
landing 7
assert_eq "and an identical upgrade still answers to the floor guard" "$RC" 1
sed -i.bak '/HARNESS_LAND_FIXED_PATHS/d' scripts/harness/config.sh
LAND_ENV="HEAD_SHA=local NORMA_HOME_FAKE=$NH FILES=scripts/harness/verify,scripts/harness/VERSION"
landing 7
assert_eq "it is the agent's without HARNESS_LAND_FIXED_PATHS too, when it touches nothing else" "$RC" 0
echo 'HARNESS_LAND_FIXED_PATHS=all' >> scripts/harness/config.sh
LAND_ENV="HEAD_SHA=local NORMA_HOME_FAKE=$NH FILES=$UP,.github/workflows/ci.yml"
landing 7
assert_eq "and with HARNESS_LAND_FIXED_PATHS=all, where nothing is left to hold back" "$RC" 0
printf '9.9.8\n' > "$NH/VERSION"
LAND_ENV="HEAD_SHA=local NORMA_HOME_FAKE=$NH FILES=scripts/harness/verify"
landing 7
assert_eq "not when the head stamps another version than the norma installed here" "$RC" 1
printf '9.9.9\n' > "$NH/VERSION"
# A downgrade is byte for byte an older norma: the default branch is ahead of it.
printf '9.9.10\n' > scripts/harness/VERSION
git add scripts/harness/VERSION && git commit -qm newer --no-verify
git update-ref refs/remotes/origin/master HEAD
printf '9.9.9\n' > scripts/harness/VERSION
git add scripts/harness/VERSION && git commit -qm older --no-verify
LAND_ENV="HEAD_SHA=local NORMA_HOME_FAKE=$NH FILES=scripts/harness/verify,scripts/harness/VERSION" BRANCH_ONLY=1
landing 7
assert_eq "nor a downgrade to the older norma installed here" "$RC" 1
assert_has "naming it" "$OUT" "it touches scripts/harness/verify, an owner path"
printf 'x\n' > scripts/harness/VERSION
git add scripts/harness/VERSION && git commit -qm unordered --no-verify
git update-ref refs/remotes/origin/master HEAD
printf '9.9.9\n' > scripts/harness/VERSION
git add scripts/harness/VERSION && git commit -qm stamped --no-verify
landing 7
assert_eq "nor over a default branch whose stamp is not a version" "$RC" 1
BRANCH_ONLY=
sed -i.bak '/HARNESS_LAND_FIXED_PATHS/d' scripts/harness/config.sh
rm -rf "$NH"
LAND_ENV="HEAD_SHA=local FLOOR_RC=1"
landing 7
assert_eq "a floor guard that finds the bar lowered makes it the owner's" "$RC" 1
assert_has "saying so" "$OUT" "the floor guard found the bar lowered"
assert_no "and merging nothing" "$LOG" "pr merge"
LAND_ENV="HEAD_SHA=local FLOOR_RC=2"
landing 7
assert_eq "so does one that could not check" "$RC" 1
assert_has "said apart" "$OUT" "the floor guard could not check it"
LAND_ENV=""
landing 7
assert_eq "a checkout that is not the pull request cannot have its floor checked" "$RC" 1
assert_has "and says which commit it is not at" "$OUT" "this checkout is not at abcdef0"
assert_no "without running the guard on the wrong code" "$OUT" "floor stub"
LAND_ENV="HEAD_SHA=local FILES_FAIL=1"
landing 7
assert_eq "files that cannot be listed are the owner's" "$RC" 1
assert_has "saying so" "$OUT" "its files could not be listed"
LAND_ENV="HEAD_SHA=local FILES="
landing 7
assert_eq "so is a file list that came back empty" "$RC" 1
LAND_ENV="HEAD_SHA=moving"
landing 7
assert_eq "a head that moved while its files were read refuses" "$RC" 1
assert_has "saying so" "$OUT" "moved while its files were read"
assert_no "and merges nothing" "$LOG" "pr merge"
rm scripts/harness/verify
LAND_ENV="HEAD_SHA=local"
landing 7
assert_eq "no gate to check the floor with is the owner's" "$RC" 1

# --landing <pr> answers the same question before land is run, from the same rules.
git checkout -q scripts/harness/verify
LAND_ENV="HEAD_SHA=local"
asking 7
assert_eq "--landing <pr> prints agent for a pull request an agent may land" "$OUT" "agent"
assert_eq "and exits 0" "$RC" 0
LAND_ENV="HEAD_SHA=local FILES=.githooks/pre-commit"
asking 7
assert_eq "and owner for one that is the owner's" "$OUT" "owner"
assert_has "saying why" "$ERR" "it touches .githooks/pre-commit, an owner path"
assert_eq "still exiting 0" "$RC" 0
LAND_ENV="HEAD_SHA=local OWNER_COMMENTS=$CMT/accept"
asking 7
assert_eq "--landing <pr> says owner for a pull request with an Owner review" "$OUT" "owner"
assert_has "and why" "$ERR" "an Owner review is on it"
asking 7 8
assert_eq "it takes one pull request at most" "$RC" 2
echo 'HARNESS_LAND_FIXED_PATHS=agent' >> scripts/harness/config.sh
git add scripts/harness/config.sh && git commit -qm config --no-verify
git update-ref refs/remotes/origin/master HEAD
LAND_ENV="HEAD_SHA=local FILES=AGENTS.md"
asking 7
assert_eq "--landing <pr> agrees: agent for what the setting hands over" "$OUT" "agent"
LAND_ENV="HEAD_SHA=local FILES=scripts/harness/verify"
asking 7
assert_eq "and owner for what it keeps" "$OUT" "owner"
sed -i.bak '/HARNESS_LAND_FIXED_PATHS/d' scripts/harness/config.sh
git rm -q docs/harness/mandatory-steps.md
LAND_ENV="HEAD_SHA=local FILES=.github/workflows/ci.yml"
landing 7
assert_eq "under Landing: owner land merges what it is given, as before" "$RC" 0
LAND_ENV="HEAD_SHA=local OWNER_COMMENTS=$CMT/accept"
landing 7
assert_eq "an Owner review included" "$RC" 0
assert_no "reading no comments at all" "$LOG" "issues/7/comments"
rm -rf "$CMT"
asking 7
assert_eq "and --landing <pr> is owner" "$OUT" "owner"
assert_no "without asking GitHub" "$LOG" "pr view"

# A review's verdict lives on the commit it vouches for: land --review <pr>
# blocking=<n> unresolved=<n> posts norma/review on the pull request's head, and
# only from a checkout at that head with nothing uncommitted - the code reviewed.
LAND_ENV="HEAD_SHA=local"
landing --review 7 blocking=0 unresolved=0
assert_eq "posts a review verdict" "$RC" 0
assert_has "as norma/review success on the head" "$LOG" \
  "api -X POST repos/me/app/statuses/$(git rev-parse HEAD) -f state=success -f context=norma/review -f description=blocking=0 unresolved=0"
assert_has "and says so" "$OUT" "norma/review success on"
landing --review 7 unresolved=0 blocking=1
assert_has "failure when anything blocks, in either order" "$LOG" "-f state=failure -f context=norma/review -f description=blocking=1 unresolved=0"
landing --review 7 blocking=0 unresolved=2
assert_has "or anything is unresolved" "$LOG" "-f state=failure"
LAND_ENV=""
landing --review 7 blocking=0 unresolved=0
assert_eq "refuses from a checkout that is not the pull request" "$RC" 1
assert_has "saying so" "$OUT" "this checkout is not at the head of me/app#7"
assert_no "and posts nothing" "$LOG" "statuses"
LAND_ENV="HEAD_SHA=local"
echo dirty >> README.md
landing --review 7 blocking=0 unresolved=0
assert_eq "refuses with uncommitted changes" "$RC" 1
assert_has "saying so" "$OUT" "uncommitted changes"
assert_no "posting nothing" "$LOG" "statuses"
git checkout -q README.md
# BRANCH_ONLY: landing would otherwise commit what is staged along with the config
echo staged >> README.md; git add README.md
BRANCH_ONLY=1
landing --review 7 blocking=0 unresolved=0
assert_eq "and with staged ones" "$RC" 1
BRANCH_ONLY=
git reset -q README.md; git checkout -q README.md
landing --review 7 blocking=00 unresolved=0
assert_has "reads counts as numbers, not strings" "$LOG" "-f state=success"
for bad in "7 blocking=0" "7 blocking=0 unresolved=x" "7 blocking=0 verdict=ok" \
  "x blocking=0 unresolved=0" "7 blocking= unresolved=0" "7 blocking=0 unresolved=0 x"; do
  landing --review $bad
  assert_eq "refuses a malformed verdict: $bad" "$RC" 2
done
LAND_ENV="HEAD_SHA=local STATUS_FAIL=1"
landing --review 7 blocking=0 unresolved=0
assert_eq "says when the verdict could not be posted" "$RC" 1
assert_has "in so many words" "$OUT" "could not post norma/review"

# HARNESS_LAND_REVIEW=required: land merges only a head with a passing verdict on it,
# whoever runs it.
echo 'HARNESS_LAND_REVIEW=required' >> scripts/harness/config.sh
LAND_ENV=""
landing 7
assert_eq "a project that requires a review refuses a head without one" "$RC" 1
assert_has "saying which head" "$OUT" "me/app#7 has no norma/review on abcdef0"
assert_has "and how to give it one" "$OUT" "scripts/harness/land --review 7 blocking=<n> unresolved=<n>"
assert_no "merging nothing" "$LOG" "pr merge"
assert_no "and not waiting for CI first" "$LOG" "pr checks 7"
LAND_ENV="REVIEW=failure REVIEW_DESC=blocking=1,unresolved=0"
landing 7
assert_eq "and a head whose review failed" "$RC" 1
assert_has "saying what it said" "$OUT" "norma/review on me/app#7 is failure (blocking=1 unresolved=0) at abcdef0"
LAND_ENV="REVIEW=success"
landing 7
assert_eq "it lands a head with a passing review" "$RC" 0
LAND_ENV="REVIEW=success BEHIND=start"
landing 7
assert_eq "and one it brought up to date after the review" "$RC" 0
LAND_ENV="REVIEW=success BEHIND=start UPDATE_PARENTS=0000000000000000,0123456789fedcba"
landing 7
assert_eq "but not one that moved beyond the update" "$RC" 1
assert_has "saying so" "$OUT" "moved beyond its update"
LAND_ENV="REVIEW=success BEHIND=start UPDATE_PARENTS=abcdef0123456789"
landing 7
assert_eq "nor a plain commit on top of the reviewed head" "$RC" 1
LAND_ENV="REVIEW=success BEHIND=start COMPARE=diverged"
landing 7
assert_eq "nor a merge of something that is not on the base" "$RC" 1
assert_no "merging nothing" "$LOG" "pr merge"
assert_has "asking only for the review status's first hundred contexts" "$LOG" "status?per_page=100"
assert_has "selecting norma/review from them" "$LOG" 'select(.context == "norma/review")'

LAND_ENV=""
landing --owner 7
assert_eq "--owner does not stand in for a review" "$RC" 1
LAND_ENV="REVIEW_FAIL=1"
landing 7
assert_eq "a review status that cannot be read refuses" "$RC" 1
assert_has "saying so" "$OUT" "could not read the review status of me/app#7"
sed -i.bak '/HARNESS_LAND_REVIEW/d' scripts/harness/config.sh
LAND_ENV=""
landing 7
assert_eq "without the setting, no review is asked for" "$RC" 0
echo 'HARNESS_LAND_REVIEW=yes' >> scripts/harness/config.sh
landing 7
assert_eq "refuses a value it does not know" "$RC" 2
assert_no "before asking GitHub anything" "$LOG" "pr "
sed -i.bak '/HARNESS_LAND_REVIEW/d' scripts/harness/config.sh

echo 'HARNESS_LAND_METHOD=squash' >> scripts/harness/config.sh
LAND_ENV=""
landing 7
assert_has "merges with the method the project configured" "$LOG" "pr merge 7 -R me/app --squash"
echo 'HARNESS_LAND_METHOD=fast-forward' >> scripts/harness/config.sh
landing 7
assert_eq "refuses a method gh does not have" "$RC" 2
assert_no "before touching GitHub" "$LOG" "pr "

# A machine with a work and a personal gh account: the active one may not see the
# repository, and the one named like its owner does.
sed -i.bak '/HARNESS_LAND_METHOD/d' scripts/harness/config.sh
LAND_ENV="FAKE_TOKEN=personal"
landing 7
assert_has "asks gh for the account named like the owner" "$LOG" "auth token --user me"
assert_has "and uses its token" "$LOG" "pr merge 7 -R me/app --merge --match-head-commit abcdef0123456789 token=personal"
LAND_ENV="FAKE_TOKEN=personal FAKE_ACCOUNT=somebody-else"
landing 7
assert_has "and leaves gh's own choice when there is no such account" "$LOG" "pr merge 7 -R me/app --merge --match-head-commit abcdef0123456789 token=none"
LAND_ENV="FAKE_TOKEN=personal GH_TOKEN=given"
landing 7
assert_has "but never overrides a token it was given" "$LOG" "token=given"
LAND_ENV="FAKE_TOKEN=personal GITHUB_TOKEN=given"
landing 7
assert_no "in either of the variables gh reads" "$LOG" "auth token"
git remote set-url origin https://github.com/me/app.git/
LAND_ENV=""
landing 7
assert_has "reads the repository from a remote with a trailing slash" "$LOG" "pr merge 7 -R me/app "
done_repo

fi # part 1
if part 2; then
# Review tiers, HARNESS_REVIEW_TIERS=on: a verdict names its tier, never below the
# minimum the pull request's files, the trusted lists and the floor set; the
# rounds are counted from the failing verdicts on its commits, and past the
# budget - or when they cannot be counted - the pull request is the owner's.
new_repo; with_land
printf '#!/bin/sh\necho "floor stub $*"\nexit ${FLOOR_RC:-0}\n' > scripts/harness/verify
chmod +x scripts/harness/verify
git add scripts/harness/verify
# commits config.sh to master and points origin at it: the trusted config
trusted() {
  git add scripts/harness/config.sh && git commit -qm config --no-verify --allow-empty
  git update-ref refs/remotes/origin/master HEAD
  git symbolic-ref refs/remotes/origin/HEAD refs/remotes/origin/master
}
# land --tier, its answer in OUT and its reasons in ERR
tiering() {
  : > "$R/gh.log"
  set +e
  OUT=$(env GH_TOKEN= GITHUB_TOKEN= $LAND_ENV FAKE_LOG="$R/gh.log" PATH="$FAKE_BIN:$PATH" \
    sh scripts/harness/land --tier "$@" 2>"$R/tier.err"); RC=$?
  ERR=$(cat "$R/tier.err"); LOG=$(cat "$R/gh.log")
  set -e
}
# Off, land is what it was: a tier is taken and not recorded, and neither the
# environment nor the branch turns tiers on.
trusted
LAND_ENV="HEAD_SHA=local"
landing --review 7 tier=deep blocking=0 unresolved=0
assert_eq "tiers off: a verdict with a tier is posted" "$RC" 0
assert_has "as it was, with no tier in it" "$LOG" "-f description=blocking=0 unresolved=0 token"
assert_has "saying the tier is not recorded" "$OUT" "tier=deep is not recorded"
LAND_ENV="HEAD_SHA=local HARNESS_REVIEW_TIERS=on HARNESS_REVIEW_QUICK_PATHS=**"
landing --review 7 blocking=0 unresolved=0
assert_eq "tiers set only in the environment are off" "$RC" 0
assert_has "and the verdict is the old one" "$LOG" "-f description=blocking=0 unresolved=0 token"
echo 'HARNESS_REVIEW_TIERS=on' >> scripts/harness/config.sh
LAND_ENV="" BRANCH_ONLY=1
landing 7
assert_eq "tiers turned on by the branch alone ask for no review" "$RC" 0
BRANCH_ONLY=
git checkout -q scripts/harness/config.sh
tiering 7
assert_eq "--tier works with tiers off too" "$RC" 0
assert_has "saying land holds nothing to it" "$ERR" "HARNESS_REVIEW_TIERS is not on"

echo 'HARNESS_REVIEW_TIERS=on' >> scripts/harness/config.sh
trusted
LAND_ENV="HEAD_SHA=local"
landing --review 7 blocking=0 unresolved=0
assert_eq "tiers on: a verdict without a tier refuses" "$RC" 2
assert_has "saying it names one" "$OUT" "a verdict names its tier"
assert_no "posting nothing" "$LOG" "statuses"
for bad in "7 tier=shallow blocking=0 unresolved=0" "7 tier= blocking=0 unresolved=0" \
  "7 blocking=0 unresolved=0 blocking=1" "7 tier=deep blocking=0"; do
  landing --review $bad
  assert_eq "refuses a malformed tiered verdict: $bad" "$RC" 2
done
landing --review 7 tier=standard blocking=0 unresolved=0
assert_eq "posts a standard verdict on code" "$RC" 0
assert_has "with its tier, minimum and round" "$LOG" \
  "-f description=tier=standard min=standard round=1/3 blocking=0 unresolved=0 token"
assert_has "after judging the floor at the head" "$OUT" "floor stub --floor"
landing --review 7 tier=deep blocking=0 unresolved=0
assert_eq "a higher tier than the minimum is fine" "$RC" 0
assert_has "recorded as such" "$LOG" "-f description=tier=deep min=standard round=1/3"
landing --review 7 tier=quick blocking=0 unresolved=0
assert_eq "a quick verdict on code refuses" "$RC" 1
assert_has "naming the file and the reason" "$OUT" "tier=quick is below the minimum for me/app#7, standard: it touches src/a.ts, which needs tests"
assert_no "posting nothing" "$LOG" "statuses"
LAND_ENV="HEAD_SHA=local FILES=docs/guide.md,README.md"
landing --review 7 tier=quick blocking=0 unresolved=0
assert_eq "a quick verdict on documentation is posted" "$RC" 0
assert_has "with quick as its minimum" "$LOG" "-f description=tier=quick min=quick"

# Every cause of a deep minimum refuses a lower tier.
echo 'HARNESS_REVIEW_DEEP_PATHS="db/**"' >> scripts/harness/config.sh
echo 'HARNESS_LAND_OWNER_PATHS="pay/**"' >> scripts/harness/config.sh
trusted
LAND_ENV="HEAD_SHA=local FILES=src/a.ts,db/schema.sql"
landing --review 7 tier=standard blocking=0 unresolved=0
assert_eq "a Deep path refuses a standard verdict" "$RC" 1
assert_has "naming it" "$OUT" "it touches db/schema.sql, a Deep path"
assert_no "posting nothing" "$LOG" "statuses"
landing --review 7 tier=deep blocking=0 unresolved=0
assert_eq "and takes a deep one" "$RC" 0
assert_has "recorded with deep as its minimum" "$LOG" "-f description=tier=deep min=deep"
assert_no "without running the floor guard it no longer needs" "$OUT" "floor stub"
LAND_ENV="HEAD_SHA=local FILES=pay/charge.ts"
landing --review 7 tier=standard blocking=0 unresolved=0
assert_eq "so does an owner path" "$RC" 1
assert_has "naming it" "$OUT" "it touches pay/charge.ts, an owner path"
LAND_ENV="HEAD_SHA=local FILES=AGENTS.md"
landing --review 7 tier=standard blocking=0 unresolved=0
assert_eq "and the harness's own owner paths" "$RC" 1
for f in scripts/harness/config.sh .githooks/pre-commit .github/workflows/ci.yml; do
  LAND_ENV="HEAD_SHA=local FILES=$f"
  landing --review 7 tier=standard blocking=0 unresolved=0
  assert_eq "a verification mechanism refuses a standard verdict: $f" "$RC" 1
  assert_has "naming it: $f" "$OUT" "it touches $f, a verification mechanism"
done
echo 'HARNESS_LAND_FIXED_PATHS=all' >> scripts/harness/config.sh
trusted
LAND_ENV="HEAD_SHA=local FILES=.github/workflows/ci.yml"
landing --review 7 tier=standard blocking=0 unresolved=0
assert_eq "a workflow is deep under HARNESS_LAND_FIXED_PATHS=all too" "$RC" 1
assert_has "as a verification mechanism" "$OUT" "it touches .github/workflows/ci.yml, a verification mechanism"
assert_no "not as an owner path" "$OUT" "an owner path"
sed -i.bak '/HARNESS_LAND_FIXED_PATHS/d' scripts/harness/config.sh
echo 'HARNESS_LAND_FIXED_PATHS=agent' >> scripts/harness/config.sh
trusted
LAND_ENV="HEAD_SHA=local FILES=AGENTS.md"
landing --review 7 tier=quick blocking=0 unresolved=0
assert_eq "an agent instruction handed to the agent is never quick" "$RC" 1
assert_has "saying why" "$OUT" "it touches AGENTS.md, which changes what agents do: never quick"
landing --review 7 tier=standard blocking=0 unresolved=0
assert_eq "and takes a standard verdict" "$RC" 0
for f in .mcp.json GEMINI.md packages/app/.codex/config.toml .github/copilot-instructions.md REVIEW.md; do
  LAND_ENV="HEAD_SHA=local FILES=$f"
  tiering 7
  assert_eq "every agent file the harness keeps is never quick: $f" "$OUT" "standard"
done
sed -i.bak '/HARNESS_LAND_FIXED_PATHS/d' scripts/harness/config.sh
trusted
LAND_ENV="HEAD_SHA=local FLOOR_RC=1"
landing --review 7 tier=standard blocking=0 unresolved=0
assert_eq "a floor guard that finds the bar lowered refuses a standard verdict" "$RC" 1
assert_has "saying so" "$OUT" "the floor guard found the bar lowered"
landing --review 7 tier=deep blocking=0 unresolved=0
assert_eq "and takes a deep one" "$RC" 0
assert_has "recording the floor in its minimum" "$LOG" "-f description=tier=deep min=deep"
LAND_ENV="HEAD_SHA=local FLOOR_RC=2"
landing --review 7 tier=standard blocking=0 unresolved=0
assert_eq "so does a floor guard that could not check" "$RC" 1
assert_has "said apart" "$OUT" "the floor guard could not check it"
for doubt in "FILES_FAIL=1:its files could not be listed" "FILES=:its file list came back empty" \
  "CHANGED_FILES=3000:it changes 3000 files, more than GitHub lists" "CHANGED_FILES=x:its file count could not be read"; do
  LAND_ENV="HEAD_SHA=local ${doubt%%:*}"
  landing --review 7 tier=standard blocking=0 unresolved=0
  assert_eq "a doubt about its files refuses a standard verdict: ${doubt%%:*}" "$RC" 1
  assert_has "as deep, for that reason: ${doubt%%:*}" "$OUT" "below the minimum for me/app#7, deep: ${doubt#*:}"
done
LAND_ENV="HEAD_SHA=local FILES=src/moved.ts PREV=db/old.sql"
landing --review 7 tier=standard blocking=0 unresolved=0
assert_eq "a file renamed out of a Deep path is deep" "$RC" 1
assert_has "by its old name" "$OUT" "it touches db/old.sql, a Deep path"

# The lists: quick, and the paths that need tests.
echo 'HARNESS_FULL_PATHS="package.json"' >> scripts/harness/config.sh
echo 'HARNESS_REVIEW_QUICK_PATHS="src/generated/**"' >> scripts/harness/config.sh
trusted
LAND_ENV="HEAD_SHA=local FILES=package.json"
tiering 7
assert_eq "a HARNESS_FULL_PATHS file outside HARNESS_CODE_PATHS is not quick" "$OUT" "standard"
assert_has "it needs tests" "$ERR" "it touches package.json, which needs tests"
LAND_ENV="HEAD_SHA=local FILES=src/generated/api.ts"
tiering 7
assert_eq "code inside HARNESS_REVIEW_QUICK_PATHS is quick" "$OUT" "quick"
assert_has "saying why" "$ERR" "every file matches HARNESS_REVIEW_QUICK_PATHS"
LAND_ENV="HEAD_SHA=local FILES=src/generated/api.ts,src/a.ts"
tiering 7
assert_eq "but not with one file outside it" "$OUT" "standard"
LAND_ENV="HEAD_SHA=local FILES=src/generated/api.ts,db/x.sql"
tiering 7
assert_eq "and a Deep path wins over it" "$OUT" "deep"
LAND_ENV="HEAD_SHA=local FILES=src/Generated/api.ts"
tiering 7
assert_eq "the list that lowers the bar matches only in its own case" "$OUT" "standard"
echo 'HARNESS_LAND_FIXED_PATHS=agent' >> scripts/harness/config.sh
echo 'HARNESS_REVIEW_QUICK_PATHS="src/generated/** AGENTS.md"' >> scripts/harness/config.sh
trusted
LAND_ENV="HEAD_SHA=local FILES=src/generated/api.ts,AGENTS.md"
tiering 7
assert_eq "and cannot make an agent instruction quick" "$OUT" "standard"
sed -i.bak '/HARNESS_LAND_FIXED_PATHS/d; /AGENTS.md"/d' scripts/harness/config.sh
for bad in "HARNESS_REVIEW_QUICK_PATHS='[':src/generated/api.ts" "HARNESS_FULL_PATHS='[':docs/a.md" \
    "HARNESS_REVIEW_QUICK_PATHS='src/[g]enerated/**':src/generated/api.ts" "HARNESS_FULL_PATHS='docs/[a].md':docs/a.md" \
    "HARNESS_REVIEW_DEEP_PATHS='src/[g]enerated/**':src/generated/api.ts"; do
  cp scripts/harness/config.sh "$R/config.keep"
  echo "${bad%:*}" >> scripts/harness/config.sh
  trusted
  LAND_ENV="HEAD_SHA=local FILES=${bad##*:}"
  tiering 7
  assert_eq "a pattern that cannot be read is deep: $bad" "$OUT" "deep"
  assert_has "saying which list: $bad" "$ERR" "holds a pattern that cannot be read"
  cp "$R/config.keep" scripts/harness/config.sh
done
trusted
# A norma upgrade identical to the norma installed here is no verification
# mechanism of its own: standard, from a checkout at its head. From anywhere else
# that cannot be told, and it is deep.
NH=$(mktemp -d)
mkdir -p "$NH/core"
cp scripts/harness/verify "$NH/core/verify"
cp scripts/harness/land "$NH/core/land"
printf '#!/bin/sh\n' > "$NH/core/run"
printf '9.9.9\n' > "$NH/VERSION"
cp "$NH/core/run" scripts/harness/run
cp "$NH/VERSION" scripts/harness/VERSION
git add scripts/harness/run scripts/harness/land scripts/harness/VERSION
trusted
LAND_ENV="HEAD_SHA=local NORMA_HOME_FAKE=$NH FILES=scripts/harness/verify,scripts/harness/VERSION"
tiering 7
assert_eq "a norma upgrade identical to the norma installed here is standard" "$OUT" "standard"
assert_has "saying a merge from elsewhere recomputes it as deep" "$ERR" "a merge run from a checkout not at"
assert_has "and that tier=deep avoids the refusal" "$ERR" "tier=deep avoids that"
landing --review 7 tier=standard blocking=0 unresolved=0
assert_eq "a standard verdict on the upgrade is posted" "$RC" 0
assert_has "saying so too" "$OUT" "recomputes the minimum as deep and refuses this tier; tier=deep avoids that"
landing --review 7 tier=deep blocking=0 unresolved=0
assert_no "a deep one has nothing to be warned of" "$OUT" "tier=deep avoids that"
LAND_ENV="HEAD_SHA=local NORMA_HOME_FAKE=$NH FILES=src/a.ts"
tiering 7
assert_no "nor does a change that leaves scripts/harness/ alone" "$ERR" "norma upgrade"
LAND_ENV="HEAD_SHA=local FILES=scripts/harness/verify,scripts/harness/VERSION"
tiering 7
assert_eq "with no norma here to compare it with, deep" "$OUT" "deep"
LAND_ENV="NORMA_HOME_FAKE=$NH FILES=scripts/harness/verify,scripts/harness/VERSION"
tiering 7
assert_eq "and from a checkout that is not its head, deep" "$OUT" "deep"
rm -rf "$NH"
# globbing off: *.lock is a pattern, not the lock files of the current directory
sed -i.bak '/HARNESS_REVIEW_DEEP_PATHS/d' scripts/harness/config.sh
echo 'HARNESS_REVIEW_DEEP_PATHS="db/** *.lock"' >> scripts/harness/config.sh
trusted
touch Cargo.lock
LAND_ENV="HEAD_SHA=local FILES=yarn.lock"
tiering 7
assert_eq "the patterns are not expanded against the working tree" "$OUT" "deep"
rm Cargo.lock
LAND_ENV="HEAD_SHA=local FILES=src/a.ts"
tiering 7
assert_eq "--tier prints the minimum" "$OUT" "standard"
assert_has "and why, on stderr" "$ERR" "land: standard: it touches src/a.ts, which needs tests"
assert_has "having judged the floor at the head" "$ERR" "floor stub --floor"
# An entry of only slashes leaves an empty alternative, which BSD grep refuses and
# GNU grep matches everywhere: a doubt, so deep on both.
cp scripts/harness/config.sh "$R/config.keep"
echo 'HARNESS_CODE_PATHS="src /"' >> scripts/harness/config.sh
trusted
for f in src/a.ts docs/a.md; do
  LAND_ENV="HEAD_SHA=local FILES=$f"
  tiering 7
  assert_eq "a code entry of only slashes is deep: $f" "$OUT" "deep"
  assert_has "saying why: $f" "$ERR" "HARNESS_CODE_PATHS holds an entry that is only slashes"
done
cp "$R/config.keep" scripts/harness/config.sh
trusted
LAND_ENV="FILES=src/a.ts"
tiering 7
assert_eq "--tier from another checkout prints the minimum of the paths" "$OUT" "standard"
assert_has "saying the floor was not judged" "$ERR" "the floor is not judged here"
assert_no "without running the guard on the wrong code" "$ERR" "floor stub"
LAND_ENV=""
landing --tier 7 8
assert_eq "--tier takes one pull request" "$RC" 2

# The change's own lists, read as text: a Deep path it adds counts, one it removes
# still counts, a quick path it adds does not - and nothing in it runs.
printf 'touch %s/ran-plain\nHARNESS_REVIEW_DEEP_PATHS="$(touch %s/ran-subst) api/**"\nHARNESS_REVIEW_QUICK_PATHS="src/**"\nHARNESS_CODE_PATHS='"'lib'"'\n' "$R" "$R" \
  >> scripts/harness/config.sh
sed -i.bak '/^HARNESS_REVIEW_DEEP_PATHS="db/d' scripts/harness/config.sh
git add scripts/harness/config.sh && git commit -qm "the change's own lists" --no-verify
LAND_ENV="HEAD_SHA=local FILES=api/v1.ts"
tiering 7
assert_eq "a Deep path the change adds counts" "$OUT" "deep"
assert_has "named" "$ERR" "it touches api/v1.ts, a Deep path"
LAND_ENV="HEAD_SHA=local FILES=db/x.sql"
tiering 7
assert_eq "one it removes still counts" "$OUT" "deep"
LAND_ENV="HEAD_SHA=local FILES=src/a.ts"
tiering 7
assert_eq "a quick path it adds does not" "$OUT" "standard"
LAND_ENV="HEAD_SHA=local FILES=lib/x.rb"
tiering 7
assert_eq "code it declares, in single quotes, is not quick" "$OUT" "standard"
assert_nofile "the change's config.sh is never run" "$R/ran-plain"
assert_nofile "nor a substitution in a list of it" "$R/ran-subst"
cp scripts/harness/config.sh "$R/pr-config"
git reset -q --hard HEAD~1
LAND_ENV="FILES=api/v1.ts PR_CONF=$R/pr-config"
tiering 7
assert_eq "read from GitHub at a head git does not have" "$OUT" "deep"
assert_has "asking for that head's config.sh" "$LOG" "contents/scripts/harness/config.sh?ref=abcdef0123456789"
LAND_ENV="FILES=api/v1.ts"
tiering 7
assert_eq "none there is no list of its own" "$OUT" "quick"
LAND_ENV="FILES=api/v1.ts PR_CONF_FAIL=1"
tiering 7
assert_eq "and one that cannot be read is deep" "$OUT" "deep"
assert_has "saying so" "$ERR" "its scripts/harness/config.sh could not be read"
assert_nofile "still never run" "$R/ran-plain"

# Rounds, counted from the failing verdicts on the pull request's commits.
H=$(git rev-parse HEAD)
C1=1111111111111111
C2=2222222222222222
LAND_ENV="HEAD_SHA=local PR_COMMITS=$H"
landing --review 7 tier=standard blocking=1 unresolved=0
assert_has "the first failing verdict is round 1" "$LOG" "-f state=failure -f context=norma/review -f description=tier=standard min=standard round=1/3 blocking=1"
assert_has "having read the statuses of every commit" "$LOG" "repos/me/app/commits/$H/statuses?per_page=100"
LAND_ENV="HEAD_SHA=local PR_COMMITS=$C1,$H FAILED=$C1"
landing --review 7 tier=standard blocking=1 unresolved=0
assert_has "after one failing verdict, round 2" "$LOG" "round=2/3"
LAND_ENV="HEAD_SHA=local PR_COMMITS=$C1,$C2,$H FAILED=$C1,$C2"
landing --review 7 tier=standard blocking=0 unresolved=0
assert_has "after two, round 3" "$LOG" "-f state=success -f context=norma/review -f description=tier=standard min=standard round=3/3"
assert_no "and a clean round 3 does not escalate" "$OUT" "did not converge"
LAND_ENV="HEAD_SHA=local PR_COMMITS=$C1,$C2,$H FAILED=$C1,$C2"
landing --review 7 tier=standard blocking=2 unresolved=1
assert_has "round 3 with blockers" "$LOG" "-f state=failure -f context=norma/review -f description=tier=standard min=standard round=3/3"
assert_has "escalates to the owner" "$OUT" "the review did not converge, and me/app#7 is now the owner's to land"
LAND_ENV="HEAD_SHA=local PR_COMMITS=$C1,$H FAILED=$C1,$C1"
landing --review 7 tier=standard blocking=0 unresolved=0
assert_has "overwritten verdicts on one commit are each counted" "$LOG" "round=3/3"
LAND_ENV="HEAD_SHA=local PR_COMMITS=$C1,$C2,$H FAILED=$C1,$C2,$H"
landing --review 7 tier=standard blocking=0 unresolved=0
assert_has "a verdict after the budget is posted" "$LOG" "-f state=success -f context=norma/review -f description=tier=standard min=standard round=4/3"
assert_has "saying the pull request stays the owner's" "$OUT" "stays the owner's to land, whatever this verdict says"
for unknown in FORCE_PUSHED=1 BASE_CHANGED=1 PR_COMMIT_COUNT=251 TIMELINE_FAIL=1 COMMITS_FAIL=1 STATUSES_FAIL=1; do
  LAND_ENV="HEAD_SHA=local $unknown"
  landing --review 7 tier=standard blocking=0 unresolved=0
  assert_has "rounds that cannot be counted are unknown: $unknown" "$LOG" "round=unknown/3"
  assert_has "and the pull request the owner's: $unknown" "$OUT" "cannot be counted"
done
echo 'HARNESS_REVIEW_MAX_ROUNDS=1' >> scripts/harness/config.sh
trusted
H=$(git rev-parse HEAD)
LAND_ENV="HEAD_SHA=local PR_COMMITS=$H"
landing --review 7 tier=standard blocking=1 unresolved=0
assert_has "the budget is the project's" "$LOG" "round=1/1"
assert_has "and spent at once with a budget of one" "$OUT" "did not converge"
for bad in 0 x -1 ''; do
  sed -i.bak '/HARNESS_REVIEW_MAX_ROUNDS/d' scripts/harness/config.sh
  echo "HARNESS_REVIEW_MAX_ROUNDS='$bad'" >> scripts/harness/config.sh
  LAND_ENV=""
  landing 7
  assert_eq "refuses a round budget that is not 1 or more: '$bad'" "$RC" 2
  assert_no "before asking GitHub anything: '$bad'" "$LOG" "pr "
done
sed -i.bak '/HARNESS_REVIEW_MAX_ROUNDS/d' scripts/harness/config.sh
echo 'HARNESS_REVIEW_TIERS=yes' >> scripts/harness/config.sh
landing 7
assert_eq "refuses a HARNESS_REVIEW_TIERS that is not on" "$RC" 2
assert_has "saying what it takes" "$OUT" "HARNESS_REVIEW_TIERS must be on or unset"
assert_no "before asking GitHub anything" "$LOG" "pr "
sed -i.bak '/HARNESS_REVIEW_TIERS=yes/d' scripts/harness/config.sh

# At the merge: a passing verdict is required, with a tier no lower than the
# minimum recorded with it nor the one its files set now.
LAND_ENV=""
landing 7
assert_eq "tiers on require a review" "$RC" 1
assert_has "naming the command, with its tier" "$OUT" "scripts/harness/land --review 7 tier=<t> blocking=<n> unresolved=<n>"
assert_no "merging nothing" "$LOG" "pr merge"
LAND_ENV="REVIEW=success"
landing 7
assert_eq "a verdict with no tier refuses" "$RC" 1
assert_has "saying so" "$OUT" "names no tier and minimum"
LAND_ENV="REVIEW=success REVIEW_DESC=tier=quick,min=quick,round=1/3,blocking=0,unresolved=0"
landing 7
assert_eq "a forged quick verdict on code refuses" "$RC" 1
assert_has "against the minimum its files set" "$OUT" "is tier quick, below the minimum its files set, standard"
assert_no "merging nothing" "$LOG" "pr merge"
LAND_ENV="REVIEW=success REVIEW_DESC=tier=standard,min=deep,round=1/3,blocking=0,unresolved=0"
landing 7
assert_eq "a tier below its own recorded minimum refuses" "$RC" 1
assert_has "saying so" "$OUT" "below the minimum recorded with it, deep"
# The floor is judged at --review, at the head; the merge trusts the minimum
# recorded there for it, wherever it runs - here, not at the head.
LAND_ENV="REVIEW=success REVIEW_DESC=tier=deep,min=deep,round=1/3,blocking=0,unresolved=0"
landing 7
assert_eq "a deep verdict recorded with the floor lands" "$RC" 0
assert_no "without judging the floor again" "$OUT" "floor stub"
# Even from a checkout at the head, with a guard that would find the bar lowered:
# judged again, the floor would make this deep and refuse it.
LAND_ENV="HEAD_SHA=local FLOOR_RC=1 REVIEW=success REVIEW_DESC=tier=standard,min=standard,round=1/3,blocking=0,unresolved=0"
landing 7
assert_eq "a standard verdict recorded with the floor lands from the head" "$RC" 0
assert_no "the merge never runs the floor guard" "$OUT" "floor stub"
LAND_ENV="REVIEW=success REVIEW_DESC=tier=standard,min=standard,round=2/3,blocking=0,unresolved=0"
landing 7
assert_eq "a standard verdict on code lands" "$RC" 0
landing --owner 7
assert_eq "--owner too" "$RC" 0
LAND_ENV=""
landing --owner 7
assert_eq "and --owner does not stand in for it" "$RC" 1

# Under Landing: agent, a review that did not converge, or whose rounds cannot be
# counted, makes the pull request the owner's. Deep is not owner.
mkdir -p docs/harness
printf '# Loop\n\n### Landing\n\nLanding: agent\n' > docs/harness/mandatory-steps.md
git add docs/harness/mandatory-steps.md
trusted
H=$(git rev-parse HEAD)
OK_DESC="REVIEW=success REVIEW_DESC=tier=standard,min=standard,round=3/3,blocking=0,unresolved=0"
LAND_ENV="HEAD_SHA=local $OK_DESC PR_COMMITS=$C1,$C2,$H FAILED=$C1,$C2"
landing 7
assert_eq "an agent lands a review that converged in the budget" "$RC" 0
LAND_ENV="HEAD_SHA=local $OK_DESC PR_COMMITS=$C1,$C2,$H FAILED=$C1,$C2,$H"
landing 7
assert_eq "not one with as many failing rounds as the budget" "$RC" 1
assert_has "saying it did not converge" "$OUT" "me/app#7 is the owner's to land: its review did not converge - 3 failing norma/review rounds, the budget is 3"
assert_no "merging nothing" "$LOG" "pr merge"
landing --owner 7
assert_eq "which the owner lands" "$RC" 0
for unknown in FORCE_PUSHED=1 BASE_CHANGED=1 PR_COMMIT_COUNT=251 STATUSES_FAIL=1; do
  LAND_ENV="HEAD_SHA=local $OK_DESC $unknown"
  landing 7
  assert_eq "rounds that cannot be counted are the owner's: $unknown" "$RC" 1
  assert_has "saying so: $unknown" "$OUT" "its review rounds cannot be counted"
done
LAND_ENV="HEAD_SHA=local FORCE_PUSHED=1"
asking 7
assert_eq "--landing <pr> agrees" "$OUT" "owner"
assert_has "and says why" "$ERR" "it was force-pushed"
# A stacked pull request whose parent was squash-merged keeps the parent's commits
# and their failing verdicts once its base changes: its rounds are not its own.
LAND_ENV="HEAD_SHA=local BASE_CHANGED=1"
asking 7
assert_eq "a pull request whose base changed is the owner's" "$OUT" "owner"
assert_has "saying why" "$ERR" "its base was changed"
LAND_ENV="HEAD_SHA=local BASE_CHANGED=1"
landing --review 7 tier=standard blocking=0 unresolved=0
assert_has "and its verdict's round is unknown" "$LOG" "round=unknown/3"
# A failing round posted while CI ran is counted before the merge too.
LAND_ENV="HEAD_SHA=local $OK_DESC PR_COMMITS=$C1,$C2,$H FAILED=$C1,$C2 FAILED_LATE=$H"
landing 7
assert_eq "a round that spends the budget while CI runs stops the merge" "$RC" 1
assert_eq "found on the second count" "$(cat "$R/gh.log.timeline")" "2"
assert_has "saying it did not converge" "$OUT" "its review did not converge - 3 failing norma/review rounds, the budget is 3 - nothing merged. The owner lands it with scripts/harness/land --owner 7"
assert_no "merging nothing" "$LOG" "pr merge"
LAND_ENV="HEAD_SHA=local $OK_DESC BASE_CHANGED=1"
landing --owner 7
assert_eq "the owner lands it whatever its rounds" "$RC" 0
LAND_ENV="HEAD_SHA=local FILES=db/x.sql REVIEW=success REVIEW_DESC=tier=deep,min=deep,round=1/3,blocking=0,unresolved=0"
landing 7
assert_eq "a deep review of a path that is not the owner's is the agent's to land" "$RC" 0
LAND_ENV="HEAD_SHA=local FILES=db/x.sql REVIEW=success REVIEW_DESC=tier=standard,min=standard,round=1/3,blocking=0,unresolved=0"
landing 7
assert_eq "at the tier it needs" "$RC" 1
assert_has "and no lower" "$OUT" "below the minimum its files set, deep: it touches db/x.sql, a Deep path"
done_repo

# --tier with no pull request: the change in this checkout, as the gate's --files
# reads it, held to the same rules - the same minimum as the pull request with
# those files, and the one the review brief takes.
new_repo; with_land; with_gate; with_run
printf '.harness/\n' > .gitignore
echo 'HARNESS_REVIEW_DEEP_PATHS="db/**"' >> scripts/harness/config.sh
git add -A && git commit -qm harness --no-verify
git update-ref refs/remotes/origin/master HEAD
git symbolic-ref refs/remotes/origin/HEAD refs/remotes/origin/master
git switch -qc feature
for case in db/x.sql:deep src/a.ts:standard docs/guide.md:quick; do
  f=${case%:*}
  mkdir -p "$(dirname "$f")" && echo x > "$f"
  LAND_ENV=""
  tiering
  assert_eq "--tier with no pull request: $f is ${case#*:}" "$OUT" "${case#*:}"
  assert_no "asking GitHub nothing: $f" "$LOG" "api"
  LOCAL=$OUT
  git add -A && git commit -qm "$f" --no-verify
  LAND_ENV="HEAD_SHA=local FILES=$f"
  tiering 7
  assert_eq "the same minimum as the pull request with that file: $f" "$LOCAL" "$OUT"
  sh scripts/harness/run brief >/dev/null
  assert_has "and the one the review brief takes: $f" "$(cat .harness/review-brief.md)" "**$OUT**, from"
  git reset -q --hard HEAD~1
done
mkdir -p db && echo x > db/x.sql
mv scripts/harness/verify scripts/harness/verify.away
tiering
assert_eq "a change set the gate cannot read is deep" "$OUT" "deep"
assert_has "saying why" "$ERR" "its change set could not be read"
mv scripts/harness/verify.away scripts/harness/verify
done_repo

fi # part 2
if part 3; then
# Mode B, HARNESS_LAND_VERIFY=local: land waits for no CI and merges on the stamp in
# a clean checkout at the head instead - its tree the head's, its base the base
# branch's tip as fetched and as GitHub reports it, and covering what the BASE's
# gate, run with --explain, requires. The gate here is a stub: EXPLAIN is its
# selection line (docs-only, declared, by default), AGAINST the base it names, EXPLAIN_FAIL a
# gate that fails and NO_SELECTION one that says nothing.
new_repo; with_land
printf 'gh.log*\nland.*\n.harness/\n' >> .git/info/exclude
cat > scripts/harness/verify <<'LBEOF'
#!/bin/sh
[ -z "${EXPLAIN_FAIL:-}" ] || exit 1
echo "harness: --explain - the change against ${AGAINST:-$(git merge-base origin/master HEAD | cut -c1-7)}; nothing runs and nothing is recorded"
sel=${EXPLAIN:-}
[ -n "$sel" ] || sel="docs-only - declared: every changed path is on the default branch's HARNESS_DOCS_ONLY_PATHS"
[ -n "${NO_SELECTION:-}" ] || echo "harness: selection: $sel"
LBEOF
chmod +x scripts/harness/verify
git add -A && git commit -qm base --no-verify
mkdir -p .harness
# A stamp as the gate writes it: $1 its mode, $2 its tree, $3 its base, $4 more
# lines (targets, evidence_mode=) as printf's %b reads them.
lb_stamp() {
  printf 'norma.stamp/2\nat=2026-12-10T00:00:00Z\nbranch=feature\nmode=%s\nselection=%s\n%bbase=%s\ntree=%s\nevidence=%s\nrun_id=nr_test\n' \
    "$1" "$1" "${4:-}" "$3" "$2" "$2" > .harness/stamp
}
# Without the setting, nothing changes: CI is waited for and no stamp is read.
LAND_ENV="HEAD_SHA=local"
landing 7
assert_eq "without HARNESS_LAND_VERIFY land still lands on CI" "$RC" 0
assert_has "waiting for its checks" "$LOG" "pr checks 7 -R me/app --watch"
assert_no "and reading no stamp" "$OUT" "local evidence"
# HARNESS_LAND_REQUIRED_CHECKS: green is only as good as the checks that ran. The
# #664/#665 shape: the code workflow switched off on the server, a planning check
# and the review status green - nothing built the code.
cp scripts/harness/config.sh "$R/config.keep"
echo 'HARNESS_LAND_REQUIRED_CHECKS="verify (linux), ci"' >> scripts/harness/config.sh
export CHECKS_JSON='[{"name":"planning","bucket":"pass"},{"name":"norma/review","bucket":"pass"}]'
landing 7
assert_eq "green checks without the required ones are refused" "$RC" 1
assert_has "naming the ones missing" "$OUT" "the checks on me/app#7 are green, but required checks did not pass: verify (linux) - not run; ci - not run. A workflow switched off or skipped? nothing merged"
assert_no "merging nothing" "$LOG" "pr merge"
export CHECKS_JSON='[{"name":"ci","bucket":"pass"},{"name":"planning","bucket":"pass"}]'
landing 7
assert_eq "one of them missing is refused" "$RC" 1
assert_has "naming that one" "$OUT" "but required checks did not pass: verify (linux) - not run."
export CHECKS_JSON='[{"name":"ci","bucket":"pass","state":"SUCCESS"},{"name":"verify (linux)","bucket":"pass","state":"SUCCESS"}]'
landing 7
assert_eq "every required check passed lands it" "$RC" 0
assert_has "merging it" "$LOG" "pr merge 7 -R me/app"
# Skipped is not passed (0.31.1): a job whose condition misfired ran nothing.
export CHECKS_JSON='[{"name":"ci","bucket":"pass","state":"SUCCESS"},{"name":"verify (linux)","bucket":"skipping","state":"SKIPPED"}]'
landing 7
assert_eq "a required check that was skipped is refused" "$RC" 1
assert_has "saying it was skipped" "$OUT" "verify (linux) - skipped, and not in HARNESS_LAND_SKIPPABLE_CHECKS"
assert_no "merging nothing" "$LOG" "pr merge"
echo 'HARNESS_LAND_SKIPPABLE_CHECKS="verify (linux)"' >> scripts/harness/config.sh
landing 7
assert_eq "unless the default branch says it may be skipped" "$RC" 0
assert_has "merging it" "$LOG" "pr merge 7 -R me/app"
# Neutral is filed in the same bucket as a skip; it is never a pass.
export CHECKS_JSON='[{"name":"ci","bucket":"pass","state":"SUCCESS"},{"name":"verify (linux)","bucket":"skipping","state":"NEUTRAL"}]'
landing 7
assert_eq "a required check that ended neutral is refused, skippable or not" "$RC" 1
assert_has "saying it was neutral" "$OUT" "verify (linux) - neutral, which is not a pass"
# A skip is something that ran to that end: a check that never appeared is not one.
export CHECKS_JSON='[{"name":"ci","bucket":"pass","state":"SUCCESS"}]'
landing 7
assert_eq "a skippable check that never appeared is refused" "$RC" 1
assert_has "as not run" "$OUT" "verify (linux) - not run"
cp "$R/config.keep" scripts/harness/config.sh
# A matrix job's name holds a comma: commas inside parentheses do not split.
echo 'HARNESS_LAND_REQUIRED_CHECKS="test (ubuntu-latest, 20), ci"' >> scripts/harness/config.sh
export CHECKS_JSON='[{"name":"ci","bucket":"pass","state":"SUCCESS"},{"name":"test (ubuntu-latest, 20)","bucket":"pass","state":"SUCCESS"}]'
landing 7
assert_eq "a required matrix job is one name" "$RC" 0
export CHECKS_JSON='[{"name":"ci","bucket":"pass","state":"SUCCESS"},{"name":"test (ubuntu-latest, 22)","bucket":"pass","state":"SUCCESS"}]'
landing 7
assert_eq "and another matrix leg does not stand in for it" "$RC" 1
assert_has "naming it whole" "$OUT" "test (ubuntu-latest, 20) - not run"
cp "$R/config.keep" scripts/harness/config.sh
# One per line reads too.
printf 'HARNESS_LAND_REQUIRED_CHECKS="ci\nverify (linux)"\n' >> scripts/harness/config.sh
export CHECKS_JSON='[{"name":"ci","bucket":"pass","state":"SUCCESS"}]'
landing 7
assert_eq "a list with one check per line is read line by line" "$RC" 1
assert_has "naming the missing line" "$OUT" "required checks did not pass: verify (linux) - not run."
cp "$R/config.keep" scripts/harness/config.sh
# A real Actions check carries its workflow; an entry that names no workflow
# matches it by name alone - a reusable workflow's "build / test" included, as a
# 0.31.0 list wrote it.
echo 'HARNESS_LAND_REQUIRED_CHECKS="build / test, ci"' >> scripts/harness/config.sh
export CHECKS_JSON='[{"name":"build / test","bucket":"pass","state":"SUCCESS","workflow":"CI"},{"name":"ci","bucket":"pass","state":"SUCCESS","workflow":"CI"}]'
landing 7
assert_eq "an unbound entry is satisfied by an Actions job of its name, slash and all" "$RC" 0
cp "$R/config.keep" scripts/harness/config.sh
# A skippable entry is matched whole: "verify (linux)" does not make "verify" one.
echo 'HARNESS_LAND_REQUIRED_CHECKS="verify, verify (linux)"' >> scripts/harness/config.sh
echo 'HARNESS_LAND_SKIPPABLE_CHECKS="verify (linux)"' >> scripts/harness/config.sh
export CHECKS_JSON='[{"name":"verify","bucket":"skipping","state":"SKIPPED","workflow":"CI"},{"name":"verify (linux)","bucket":"skipping","state":"SKIPPED","workflow":"CI"}]'
landing 7
assert_eq "a skippable entry does not make another that it contains skippable" "$RC" 1
assert_has "naming the one that is not" "$OUT" "required checks did not pass: verify - skipped, and not in HARNESS_LAND_SKIPPABLE_CHECKS."
cp "$R/config.keep" scripts/harness/config.sh
# "<workflow> :: <job>": a commit status of that name has no workflow, so it does
# not stand in for the job, and neither does a job of another workflow.
echo 'HARNESS_LAND_REQUIRED_CHECKS="CI :: verify"' >> scripts/harness/config.sh
export CHECKS_JSON='[{"name":"verify","bucket":"pass","state":"SUCCESS","workflow":""}]'
landing 7
assert_eq "a check bound to its workflow is not satisfied by a status of its name" "$RC" 1
assert_has "saying which workflow did not run it" "$OUT" "CI :: verify - not run by the workflow CI"
export CHECKS_JSON='[{"name":"verify","bucket":"pass","state":"SUCCESS","workflow":"Other"}]'
landing 7
assert_eq "nor by a job of its name in another workflow" "$RC" 1
assert_has "saying so" "$OUT" "CI :: verify - not run by the workflow CI"
export CHECKS_JSON='[{"name":"verify","bucket":"pass","state":"SUCCESS","workflow":"CI"}]'
landing 7
assert_eq "and is by the job of that workflow" "$RC" 0
export CHECKS_JSON_FAIL=1
landing 7
assert_eq "checks that cannot be read for the required ones are refused" "$RC" 1
unset CHECKS_JSON CHECKS_JSON_FAIL
cp "$R/config.keep" scripts/harness/config.sh
echo 'HARNESS_LAND_VERIFY=local' >> scripts/harness/config.sh
git add -A && git commit -qm modeb --no-verify
# origin is a bare repository from here on, so land's fetch of the base is real;
# its path ends in me/app.git, so the pull request is still me/app#7.
LB_REMOTE="$R.remote/me/app.git"
mkdir -p "$R.remote/me" && git init -q --bare "$LB_REMOTE"
git remote set-url origin "$LB_REMOTE"
git push -q origin master --no-verify
git fetch -q origin && git symbolic-ref refs/remotes/origin/HEAD refs/remotes/origin/master
LB_BASE=$(git rev-parse HEAD)
git switch -q -c feature
mkdir -p src && echo a > src/a.ts && git add -A && git commit -qm change --no-verify
LANDING_TREE=$(git rev-parse HEAD^{tree})
BRANCH_ONLY=1
LAND_ENV="HEAD_SHA=local BASE_REMOTE=$LB_REMOTE"
landing 7
assert_eq "on local evidence, no stamp is refused" "$RC" 1
assert_has "saying so" "$OUT" "no verification stamp in this checkout"
assert_no "merging nothing" "$LOG" "pr merge"
assert_no "and waiting for no CI" "$LOG" "pr checks 7 -R me/app --watch"
lb_stamp changed "$LANDING_TREE" "$LB_BASE" 'target=src/a\n'
echo stray > stray.txt
landing 7
assert_eq "a checkout with a file the head does not have is refused" "$RC" 1
assert_has "saying so" "$OUT" "this checkout has changes the head does not"
assert_no "merging nothing" "$LOG" "pr merge"
rm stray.txt
lb_stamp changed "$(git hash-object -t tree /dev/null)" "$LB_BASE"
landing 7
assert_eq "a stamp for another tree is refused" "$RC" 1
assert_has "naming both trees" "$OUT" "and $(git rev-parse HEAD | cut -c1-7) is tree $LANDING_TREE"
assert_no "merging nothing" "$LOG" "pr merge"
# The mutant: the same land without the tree comparison lands that stamp, so the
# assertion above is what holds the comparison in place. Being a change to the
# checkout itself, it skips the clean-checkout check too, and the comparison after
# the merge, which would otherwise catch the tree that landed.
sed 's/\[ "\$le_tree" = "\$le_head_tree" \]/true/; s/\[ -z "\$le_dirty" \]/true/; s/\[ "\$lt_tree" = "\$le_tree" \]/true/' scripts/harness/land > "$R/land.mutant"
cp scripts/harness/land "$R/land.keep"; cp "$R/land.mutant" scripts/harness/land
landing 7
assert_eq "a land that skips the tree comparison would land it (the mutant)" "$RC" 0
cp "$R/land.keep" scripts/harness/land
lb_stamp changed "$LANDING_TREE" 0123456789abcdef0123456789abcdef01234567
landing 7
assert_eq "a stamp whose base is not in the head's history is refused" "$RC" 1
assert_has "saying so" "$OUT" "is not in the history of"
# The base moves on after the stamp: the head still has the old base in its
# history, GitHub says nothing is behind, and the stamp judged an older base.
git switch -q master
echo news > NEWS.md && git add -A && git commit -qm news --no-verify
git push -q origin master --no-verify
LB_TIP=$(git rev-parse HEAD)
git switch -q feature
lb_stamp changed "$LANDING_TREE" "$LB_BASE" 'target=src/a\n'
landing 7
assert_eq "a stamp against a base that has moved on is refused" "$RC" 1
assert_has "saying against what and where the base is now" "$OUT" "the stamp was verified against $(echo "$LB_BASE" | cut -c1-7), and master is now at $(echo "$LB_TIP" | cut -c1-7) - bring master in, verify again on the current base"
assert_no "merging nothing" "$LOG" "pr merge"
git merge -q --no-edit --no-verify master
LB_BASE=$LB_TIP
LANDING_TREE=$(git rev-parse HEAD^{tree})
lb_stamp changed "$LANDING_TREE" "$LB_BASE" 'target=src/a\n'
LAND_ENV="HEAD_SHA=local BASE_OID=0123456789abcdef0123456789abcdef01234567"
landing 7
assert_eq "a base GitHub reports elsewhere than the fetch found it is refused" "$RC" 1
assert_has "saying both" "$OUT" "master is at $LB_BASE as fetched and at 0123456789abcdef0123456789abcdef01234567 as GitHub reports it"
LAND_ENV="HEAD_SHA=local BASE_REMOTE=$LB_REMOTE"
git remote set-url origin "$R.remote/gone/me/app.git"
landing 7
assert_eq "a base that cannot be fetched is refused" "$RC" 1
assert_has "saying so" "$OUT" "could not fetch master, the base of me/app#7"
git remote set-url origin "$LB_REMOTE"
lb_stamp docs-only "$LANDING_TREE" "$LB_BASE"
export EXPLAIN=src/a
landing 7
assert_eq "a docs-only stamp on a change that needs tests is refused" "$RC" 1
assert_has "saying so" "$OUT" "the stamp is docs-only, and me/app#7 changes what needs tests"
assert_no "merging nothing" "$LOG" "pr merge"
unset EXPLAIN
landing 7
assert_eq "a docs-only stamp lands a change the base's gate calls docs-only, declared" "$RC" 0
# Any other docs-only line - a gate from before 0.31.1, or one that does not say
# every path is declared - lands nothing untested: the full suite is required.
export EXPLAIN="docs-only - nothing that needs tests changed"
landing 7
assert_eq "a docs-only line that does not say the paths are declared lands no docs-only stamp" "$RC" 1
assert_has "saying why and the way out" "$OUT" "the gate of master says me/app#7 needs no tests, but not that every path is on its HARNESS_DOCS_ONLY_PATHS (docs-only - nothing that needs tests changed) - on local evidence that lands nothing untested: scripts/harness/verify --full; nothing merged"
assert_no "merging nothing" "$LOG" "pr merge"
lb_stamp changed "$LANDING_TREE" "$LB_BASE" 'target=src/a\n'
landing 7
assert_eq "nor a selection" "$RC" 1
lb_stamp full "$LANDING_TREE" "$LB_BASE"
landing 7
assert_eq "a full run lands it" "$RC" 0
export EXPLAIN="FULL docs_undeclared - a mandatory trigger, before any selector"
lb_stamp docs-only "$LANDING_TREE" "$LB_BASE"
landing 7
assert_eq "a docs-only stamp where the base's gate finds paths not declared is refused" "$RC" 1
assert_has "the full suite is required" "$OUT" "requires the full suite of me/app#7 (FULL docs_undeclared"
unset EXPLAIN
lb_stamp docs-only "$LANDING_TREE" "$LB_BASE"
export EXPLAIN="FULL scripts/harness/verify - a mandatory trigger, before any selector"
lb_stamp changed "$LANDING_TREE" "$LB_BASE" 'target=src/a\n'
landing 7
assert_eq "a selection where the base's gate requires the full suite is refused" "$RC" 1
assert_has "saying so" "$OUT" "the gate of master requires the full suite of me/app#7 (FULL scripts/harness/verify - a mandatory trigger, before any selector), and the stamp is changed"
assert_no "merging nothing" "$LOG" "pr merge"
lb_stamp reused "$LANDING_TREE" "$LB_BASE" 'target=src/a\nevidence_mode=changed\n'
landing 7
assert_eq "so is the reuse of a selection" "$RC" 1
lb_stamp reused "$LANDING_TREE" "$LB_BASE" 'evidence_mode=full\n'
landing 7
assert_eq "the reuse of a full run covers it" "$RC" 0
lb_stamp full "$LANDING_TREE" "$LB_BASE"
landing 7
assert_eq "as does a full run" "$RC" 0
export EXPLAIN="none - no selector is enabled on the default branch, so a named run"
lb_stamp selected "$LANDING_TREE" "$LB_BASE" 'target=src/a\n'
landing 7
assert_eq "with no selector on the base, a named run is refused" "$RC" 1
assert_has "the full suite is required" "$OUT" "requires the full suite of me/app#7"
export EXPLAIN="src/a src/b"
landing 7
assert_eq "a selection missing a target the base's gate selects is refused" "$RC" 1
assert_has "naming it" "$OUT" "the gate of master selects src/b for me/app#7, and the stamp did not run it"
assert_no "merging nothing" "$LOG" "pr merge"
lb_stamp reused "$LANDING_TREE" "$LB_BASE" 'target=src/a\ntarget=src/b\nevidence_mode=docs-only\n'
landing 7
assert_eq "the reuse of a run that ran no test is refused" "$RC" 1
assert_has "saying so" "$OUT" "the stamp reuses 'docs-only', not a run land accepts"
lb_stamp selected "$LANDING_TREE" "$LB_BASE" 'target=src/b\ntarget=src/a\n'
landing 7
assert_eq "a selection with every target the base's gate selects lands" "$RC" 0
unset EXPLAIN
LAND_ENV="HEAD_SHA=local BASE_REMOTE=$LB_REMOTE EXPLAIN_FAIL=1"
landing 7
assert_eq "a base gate that cannot explain the change is refused" "$RC" 1
assert_has "saying so" "$OUT" "the gate of master could not say what me/app#7 requires"
LAND_ENV="HEAD_SHA=local BASE_REMOTE=$LB_REMOTE NO_SELECTION=1"
landing 7
assert_eq "an explanation with no selection is refused" "$RC" 1
assert_has "saying so" "$OUT" "the gate of master gave no single selection for me/app#7"
LAND_ENV="HEAD_SHA=local BASE_REMOTE=$LB_REMOTE AGAINST=0000000"
landing 7
assert_eq "an explanation against another base is refused" "$RC" 1
assert_has "saying so" "$OUT" "the gate of master did not judge me/app#7 against $(echo "$LB_BASE" | cut -c1-7)"
LAND_ENV="BASE_REMOTE=$LB_REMOTE"
landing 7
assert_eq "from a checkout not at the head it is refused" "$RC" 1
assert_has "saying so" "$OUT" "this checkout is not at the head of me/app#7"
assert_no "merging nothing" "$LOG" "pr merge"
LAND_ENV="HEAD_SHA=local BASE_REMOTE=$LB_REMOTE BEHIND=start"
landing 7
assert_eq "a pull request behind its base is refused" "$RC" 1
assert_has "saying how to bring it up to date" "$OUT" "me/app#7 is behind its base, and on local evidence land does not update it - bring it up to date locally, verify, push, and land again - nothing merged"
assert_no "never updated" "$LOG" "update-branch"
LAND_ENV="HEAD_SHA=local BASE_REMOTE=$LB_REMOTE COMMENT_FAIL=1"
landing 7
assert_eq "an acceptance that cannot be recorded is refused" "$RC" 1
assert_has "saying so" "$OUT" "could not record the acceptance on me/app#7 - nothing merged"
assert_no "merging nothing" "$LOG" "pr merge"
LAND_ENV="HEAD_SHA=local BASE_REMOTE=$LB_REMOTE"
landing 7
assert_eq "a stamp for the head's tree lands it" "$RC" 0
assert_no "without waiting for CI" "$LOG" "pr checks 7 -R me/app --watch"
assert_has "saying what it accepted" "$OUT" "accepted on local evidence: stamp tree $LANDING_TREE, mode selected, run nr_test"
assert_has "recording it on the pull request" "$LOG" "pr comment 7 -R me/app --body land: accepted on local evidence: stamp tree $LANDING_TREE"
assert_has "and merging pinned to the head" "$LOG" "pr merge 7 -R me/app --merge --match-head-commit $(git rev-parse HEAD)"
assert_nofile "leaving nothing of the base's gate behind" "$(ls -d .harness/land.* 2>/dev/null || echo .harness/land.none)"
# The branch's own gate does not decide: one that calls everything docs-only is
# not the one asked, the base's is.
printf '#!/bin/sh\necho "harness: --explain - the change against $(git merge-base origin/master HEAD | cut -c1-7); x"\necho "harness: selection: docs-only - nothing that needs tests changed"\n' > scripts/harness/verify
git add -A && git commit -qm "call myself docs-only" --no-verify
LANDING_TREE=$(git rev-parse HEAD^{tree})
lb_stamp docs-only "$LANDING_TREE" "$LB_BASE"
export EXPLAIN=src/a
landing 7
assert_eq "a branch that rewrites its own gate to say docs-only is still refused" "$RC" 1
assert_has "on the base's gate's word" "$OUT" "the stamp is docs-only, and me/app#7 changes what needs tests"
unset EXPLAIN
# After the merge, the tree that landed is the stamped one - unless something
# landed on the base between the check and the merge (no strict rule on the
# server), which land cannot prevent and says. The merge is done, so it is no
# refusal: exit 3, which nothing should retry (0.31.2, Dec-2), and the incident
# on the first channel that takes it - a norma/landed status on the commit it
# landed as, a comment, a file in the git common directory - with every fact on
# stderr whatever happens. Last here: the race moves the base.
LAND_ENV="HEAD_SHA=local BASE_REMOTE=$LB_REMOTE MERGE_OID=nothing"
landing 7
assert_eq "a merge whose commit cannot be read exits 3, not a refusal" "$RC" 3
assert_has "saying the base's tree is not known" "$OUT" "land: LANDED UNVERIFIED: merged me/app#7, but could not read the commit it landed as, so whether master holds the verified tree is not known - verify master now, and do not land again until it is verified"
assert_no "with no commit to put a status on" "$LOG" "norma/landed"
assert_has "so it comments on the pull request" "$LOG" "pr comment 7 -R me/app --body land: LANDED UNVERIFIED: merged me/app#7"
assert_has "saying where it is recorded" "$OUT" "the incident is recorded in a comment on me/app#7"
LB_GONE=0123456789abcdef0123456789abcdef01234567
LAND_ENV="HEAD_SHA=local BASE_REMOTE=$LB_REMOTE MERGE_OID=$LB_GONE"
landing 7
assert_eq "a landed commit whose tree cannot be read exits 3" "$RC" 3
assert_has "an error status on it: not checked is not a divergence" "$LOG" \
  "api -X POST repos/me/app/statuses/$LB_GONE -f state=error -f context=norma/landed -f description=#7: the landed tree could not be checked against the verified one"
assert_has "saying where it is recorded" "$OUT" "the incident is recorded in the norma/landed status (error) on $LB_GONE"
assert_no "and no comment then" "$LOG" "--body land: LANDED"
assert_has "every fact on stderr" "$OUT" "landed_commit=$LB_GONE"
assert_has "the tree to verify among them" "$OUT" "verified_tree=$LANDING_TREE"
# The facts are on stderr, and a stderr nobody can write to stops no channel.
set +e
LB_ERR=$(env GH_TOKEN= GITHUB_TOKEN= HEAD_SHA=local BASE_REMOTE=$LB_REMOTE MERGE_OID=$LB_GONE FAKE_LOG="$R/gh.log" \
  PATH="$FAKE_BIN:$PATH" sh scripts/harness/land 7 2>&1 >/dev/null)
set -e
assert_has "on stderr: the first line" "$LB_ERR" "land: LANDED UNVERIFIED: merged me/app#7 as 0123456"
assert_has "on stderr: the facts" "$LB_ERR" "verified_tree=$LANDING_TREE"
: > "$R/gh.log"
set +e
env GH_TOKEN= GITHUB_TOKEN= HEAD_SHA=local BASE_REMOTE=$LB_REMOTE MERGE_OID=$LB_GONE FAKE_LOG="$R/gh.log" \
  PATH="$FAKE_BIN:$PATH" sh scripts/harness/land 7 >/dev/null 2>&-
RC=$?
set -e
assert_eq "with stderr closed it still exits 3" "$RC" 3
assert_has "and still posts the status" "$(cat "$R/gh.log")" "statuses/$LB_GONE -f state=error -f context=norma/landed"
LAND_ENV="HEAD_SHA=local BASE_REMOTE=$LB_REMOTE MERGE_OID=$LB_GONE LANDED_STATUS_FAIL=1"
landing 7
assert_eq "a status that cannot be posted still exits 3" "$RC" 3
assert_has "falling back to a comment" "$LOG" "pr comment 7 -R me/app --body land: LANDED UNVERIFIED: merged me/app#7"
assert_has "saying so" "$OUT" "the incident is recorded in a comment on me/app#7"
LB_COMMON=$(git rev-parse --git-common-dir)
LAND_ENV="HEAD_SHA=local BASE_REMOTE=$LB_REMOTE MERGE_OID=$LB_GONE LANDED_STATUS_FAIL=1 INCIDENT_COMMENT_FAIL=1"
landing 7
assert_eq "neither posted: still 3" "$RC" 3
LB_INC=$(ls "$LB_COMMON"/norma/land-incidents/me-app-7-*.txt 2>/dev/null | head -n 1)
assert_has "recorded in a file in the git common directory" "$OUT" "the incident is recorded in $(cd "$LB_COMMON" && pwd -P)/norma/land-incidents/me-app-7-"
assert_has "naming the tree to verify" "$(cat "$LB_INC" 2>/dev/null)" "verified_tree=$LANDING_TREE"
assert_has "and the commit it landed as" "$(cat "$LB_INC" 2>/dev/null)" "landed_commit=$LB_GONE"
rm -rf "$LB_COMMON/norma"
: > "$LB_COMMON/norma"
landing 7
assert_eq "nowhere to record it: still 3" "$RC" 3
assert_has "saying stderr is its only record" "$OUT" "the incident could not be recorded anywhere: the lines above are its only record"
assert_has "which holds the facts" "$OUT" "verified_tree=$LANDING_TREE"
rm -f "$LB_COMMON/norma"
# A merge gh answers with an error, and GitHub made: under mode B it is this merge
# only at the pinned head, and the tree that landed is checked as after any merge.
LAND_ENV="HEAD_SHA=local BASE_REMOTE=$LB_REMOTE MERGE_LOST=1"
landing 7 me/site#3
assert_eq "on local evidence, a merge answered with an error, and made, lands" "$RC" 0
assert_has "saying it merged" "$OUT" "merged me/app#7"
assert_no "not that GitHub refused it" "$OUT" "refused"
assert_eq "merging once" "$(grep -c "pr merge 7" "$R/gh.log")" "1"
assert_has "and its companion after it" "$OUT" "merged me/site#3"
LAND_ENV="HEAD_SHA=local BASE_REMOTE=$LB_REMOTE MERGE_LOST=1 MERGE_OID=$LB_GONE"
landing 7
assert_eq "one whose landed tree cannot be read exits 3" "$RC" 3
assert_has "as any merge whose tree cannot be checked" "$LOG" "statuses/$LB_GONE -f state=error -f context=norma/landed"
LAND_ENV="HEAD_SHA=local BASE_REMOTE=$LB_REMOTE MERGE_LOST=1 LOST_HEAD=fedcba9876543210fedcba9876543210fedcba98"
landing 7
assert_eq "one merged at a head this run did not pin exits 3" "$RC" 3
assert_has "saying so" "$OUT" "LANDED UNVERIFIED: me/app#7 is merged at fedcba9, not at $(git rev-parse HEAD | cut -c1-7), the head this run verified and pinned"
LAND_ENV="HEAD_SHA=local BASE_REMOTE=$LB_REMOTE MERGE_LOST=1 LOST_HEAD=unreadable"
landing 7
assert_eq "one merged at a head that cannot be read exits 3" "$RC" 3
assert_has "saying the head could not be read, not that it is another" "$OUT" "LANDED UNVERIFIED: me/app#7 is merged, but its head could not be read"
LAND_ENV="HEAD_SHA=local BASE_REMOTE=$LB_REMOTE MERGE_LOST=1 LOST_STATE=unreadable"
landing 7
assert_eq "one whose outcome cannot be read is 4 (I-1 (e))" "$RC" 4
assert_has "saying it cannot tell" "$OUT" "land: MERGE OUTCOME UNKNOWN: could not tell whether me/app#7 merged"
assert_has "naming the tree it verified" "$OUT" "verified_tree=$LANDING_TREE"
assert_has "what MERGED means on local evidence: a run again checks it" "$OUT" "MERGED: run land again, which checks what merged and never merges it again"
assert_no "never that nothing merged" "$OUT" "nothing merged"
assert_no "nor an incident that claims a merge" "$LOG" "norma/landed"
assert_no "on GitHub or in a comment" "$LOG" "LANDED UNVERIFIED"
assert_eq "and never retrying the merge" "$(grep -c "pr merge 7" "$R/gh.log")" "1"
# Run again on a pull request already merged, land merges nothing and checks what
# merged instead, held to what land recorded on the pull request: its acceptance of
# the merged head. Success only on all of it - the merged head has the stamp's tree,
# land's own acceptance of that head, tree, mode and run is on the pull request,
# and the commit it landed as has that tree, is on the base and descends from the
# stamp's base. A landed commit that contradicts the acceptance - another tree, off
# the base - is the incident, exit 3, from any checkout; a checkout that only lacks
# the evidence - no acceptance, no stamp it names - cannot accredit the merge and
# says so, 1, posting nothing (I-1, finding 1). Here the merge is the one GitHub
# made: the head, on master.
LB_HEAD=$(git rev-parse HEAD)
LB_ACCEPT="land: accepted on local evidence: stamp tree $LANDING_TREE, mode docs-only, run nr_test (head $LB_HEAD)"
jq -n --arg b "$LB_ACCEPT" '[{author_association: "OWNER", body: $b}]' > "$R.remote/accepted.json"
jq -n --arg b "$LB_ACCEPT" '[{author_association: "NONE", body: $b}]' > "$R.remote/accepted-elsewhere.json"
git push -q --no-verify "$LB_REMOTE" "$LB_HEAD:refs/heads/master"
LAND_ENV="HEAD_SHA=local MAIN_STATE=MERGED OWNER_COMMENTS=$R.remote/accepted.json"
landing 7
assert_eq "run again on its own verified merge, land exits 0" "$RC" 0
assert_has "saying what it found and that it merged nothing" "$OUT" \
  "me/app#7 was already merged as $(echo "$LB_HEAD" | cut -c1-7) at $(echo "$LB_HEAD" | cut -c1-7), with the verified tree $(echo "$LANDING_TREE" | cut -c1-7), accepted by land (run nr_test) - this run merged nothing"
assert_no "merging nothing" "$LOG" "pr merge"
assert_no "recording no incident" "$LOG" "norma/landed"
assert_no "and no new acceptance" "$LOG" "pr comment"
LAND_ENV="HEAD_SHA=local MAIN_STATE=MERGED OWNER_COMMENTS=$R.remote/accepted.json CO_STATE=OPEN"
landing 7 me/site#3
assert_eq "with its companion left open, 1" "$RC" 1
assert_has "naming it" "$OUT" "me/app#7 merged, but me/site#3 was not merged - merge it by hand"
assert_no "merging neither" "$LOG" "pr merge"
LAND_ENV="HEAD_SHA=local MAIN_STATE=MERGED OWNER_COMMENTS=$R.remote/accepted.json CO_STATE=MERGED"
landing 7 me/site#3
assert_eq "with its companion merged too, 0" "$RC" 0
assert_has "saying so" "$OUT" "me/site#3 was already merged - this run merged nothing"
assert_no "merging neither" "$LOG" "pr merge"
# config.sh on master now says mode B, and nothing says this merge ran under it: a
# merge with no acceptance - a land on CI evidence, a person - is held to no
# verified tree, whatever the setting the merge itself may have brought in.
LAND_ENV="HEAD_SHA=local MAIN_STATE=MERGED"
landing 7
assert_eq "without land's acceptance on it, a merge is not accredited: 1" "$RC" 1
assert_has "saying what is missing" "$OUT" "this run merged nothing, and land has no record that the merge was its own: no acceptance of $(echo "$LB_HEAD" | cut -c1-7) by land is on the pull request"
assert_no "raising no alarm on GitHub" "$LOG" "norma/landed"
assert_no "nor in a comment" "$LOG" "pr comment"
assert_no "never that nothing merged" "$OUT" "nothing merged"
assert_no "merging nothing" "$LOG" "pr merge"
LAND_ENV="HEAD_SHA=local MAIN_STATE=MERGED OWNER_COMMENTS=$R.remote/accepted-elsewhere.json"
landing 7
assert_eq "nor with one from someone outside the repository's people" "$RC" 1
assert_no "raising no alarm" "$LOG" "norma/landed"
mv .harness/stamp "$R.remote/stamp.keep"
LAND_ENV="HEAD_SHA=local MAIN_STATE=MERGED OWNER_COMMENTS=$R.remote/accepted.json"
landing 7
assert_eq "without a stamp in this checkout, a merge that holds the accepted tree: 1" "$RC" 1
assert_has "saying what it checked and what it cannot" "$OUT" "it landed the tree land accepted for that head, $(echo "$LANDING_TREE" | cut -c1-7) - but this checkout holds no stamp that acceptance names (another checkout, or a later verify), so this run cannot accredit the merge as land's own"
assert_no "raising no alarm on GitHub" "$LOG" "norma/landed"
assert_no "nor in a comment" "$LOG" "pr comment"
assert_no "merging nothing" "$LOG" "pr merge"
mv "$R.remote/stamp.keep" .harness/stamp
# A later verify of the same tree: another run, so not the stamp land accepted.
sed 's/^run_id=nr_test$/run_id=nr_later/' .harness/stamp > "$R.remote/stamp.later"
cp .harness/stamp "$R.remote/stamp.keep"; cp "$R.remote/stamp.later" .harness/stamp
landing 7
assert_eq "with a stamp of a later run: 1, not accredited" "$RC" 1
assert_has "saying so" "$OUT" "this checkout holds no stamp that acceptance names"
assert_no "raising no alarm" "$LOG" "norma/landed"
cp "$R.remote/stamp.keep" .harness/stamp
LAND_ENV="HEAD_SHA=local MAIN_STATE=MERGED OWNER_COMMENTS=$R.remote/accepted.json MERGE_OID=$LB_GONE"
landing 7
assert_eq "a landed commit whose tree cannot be read: 3" "$RC" 3
assert_has "an error status on it" "$LOG" "statuses/$LB_GONE -f state=error -f context=norma/landed"
assert_no "merging nothing" "$LOG" "pr merge"
# What this checkout cannot read is no fact about the merge: 1, nothing posted -
# the base it cannot fetch, the head, the base's name, the commit it landed as.
lb_url=$(git remote get-url origin)
git remote set-url origin "$R.remote/nowhere/me/app.git"
landing 7
git remote set-url origin "$lb_url"
assert_eq "a base this checkout cannot fetch leaves it unjudged: 1" "$RC" 1
assert_has "saying so" "$OUT" "master could not be fetched here, so what merged was not checked - run land again to check it"
assert_no "raising no alarm" "$LOG" "norma/landed"
assert_no "nor in a comment" "$LOG" "pr comment"
LAND_ENV="HEAD_SHA= MAIN_STATE=MERGED OWNER_COMMENTS=$R.remote/accepted.json"
landing 7
assert_eq "a head that cannot be read leaves it unjudged: 1" "$RC" 1
assert_has "saying so" "$OUT" "its head could not be read, so what merged was not checked"
assert_no "raising no alarm" "$LOG" "norma/landed"
LAND_ENV="HEAD_SHA=local BASE_NAME= MAIN_STATE=MERGED OWNER_COMMENTS=$R.remote/accepted.json"
landing 7
assert_eq "a base branch that cannot be read leaves it unjudged: 1" "$RC" 1
assert_has "saying so" "$OUT" "its base branch could not be read, so what merged was not checked"
assert_no "raising no alarm" "$LOG" "norma/landed"
LAND_ENV="HEAD_SHA=local MAIN_STATE=MERGED OWNER_COMMENTS=$R.remote/accepted.json MERGE_OID=nothex"
landing 7
assert_eq "a commit it landed as that cannot be read leaves it unjudged: 1" "$RC" 1
assert_has "saying so" "$OUT" "the commit it landed as could not be read, so what merged was not checked"
assert_no "raising no alarm" "$LOG" "norma/landed"
# Another tree that still holds the base's files: config.sh is read from it.
lb_blob=$(echo other | git hash-object -w --stdin)
GIT_INDEX_FILE="$R.remote/other.idx" git read-tree "$LB_HEAD"
GIT_INDEX_FILE="$R.remote/other.idx" git update-index --add --cacheinfo "100644,$lb_blob,OTHER.md"
LB_OTHER=$(git commit-tree -p "$LB_HEAD" -m other "$(GIT_INDEX_FILE="$R.remote/other.idx" git write-tree)")
rm -f "$R.remote/other.idx"
git push -q --no-verify "$LB_REMOTE" "$LB_OTHER:refs/heads/master"
LAND_ENV="HEAD_SHA=local MAIN_STATE=MERGED OWNER_COMMENTS=$R.remote/accepted.json MERGE_OID=$LB_OTHER"
landing 7
assert_eq "a landed tree that is not the verified one: 3" "$RC" 3
assert_has "a failure status on the commit it landed as" "$LOG" "statuses/$LB_OTHER -f state=failure -f context=norma/landed"
assert_has "saying so" "$OUT" "me/app#7 was already merged, but master received tree"
mv .harness/stamp "$R.remote/stamp.keep"
landing 7
assert_eq "from a checkout with no stamp too: the acceptance says what was verified" "$RC" 3
assert_has "a failure status on it all the same" "$LOG" "statuses/$LB_OTHER -f state=failure -f context=norma/landed"
mv "$R.remote/stamp.keep" .harness/stamp
# The policy the merge ran under is the one land recorded, not the config.sh the
# merge brought in: a merge that switched master to mode A is still judged on the
# acceptance it was made under (I-1, finding 2).
grep -v '^HARNESS_LAND_VERIFY=' scripts/harness/config.sh > "$R.remote/config.a"
lb_cblob=$(git hash-object -w "$R.remote/config.a")
GIT_INDEX_FILE="$R.remote/a.idx" git read-tree "$LB_OTHER"
GIT_INDEX_FILE="$R.remote/a.idx" git update-index --cacheinfo "100644,$lb_cblob,scripts/harness/config.sh"
LB_MODEA=$(git commit-tree -p "$LB_HEAD" -m "to mode A" "$(GIT_INDEX_FILE="$R.remote/a.idx" git write-tree)")
rm -f "$R.remote/a.idx"
git push -q --no-verify -f "$LB_REMOTE" "$LB_MODEA:refs/heads/master"
git update-ref refs/remotes/origin/master "$LB_MODEA"
LAND_ENV="HEAD_SHA=local MAIN_STATE=MERGED OWNER_COMMENTS=$R.remote/accepted.json MERGE_OID=$LB_MODEA"
landing 7
assert_eq "a merge that switched master to mode A is still held to its acceptance: 3" "$RC" 3
assert_has "a failure status on it" "$LOG" "statuses/$LB_MODEA -f state=failure -f context=norma/landed"
assert_no "not passed off as a merge land has no record of" "$OUT" "has no record that the merge was its own"
git push -q --no-verify -f "$LB_REMOTE" "$LB_HEAD:refs/heads/master"
git update-ref refs/remotes/origin/master "$LB_HEAD"
LB_SIDE=$(git commit-tree -p "$LB_HEAD" -m side "$LANDING_TREE")
LAND_ENV="HEAD_SHA=local MAIN_STATE=MERGED OWNER_COMMENTS=$R.remote/accepted.json MERGE_OID=$LB_SIDE"
landing 7
assert_eq "a landed commit with the verified tree that is not on the base: 3" "$RC" 3
assert_has "saying so" "$OUT" "is not on master as fetched"
lb_stamp docs-only "$LANDING_TREE" "$LB_GONE"
LAND_ENV="HEAD_SHA=local MAIN_STATE=MERGED OWNER_COMMENTS=$R.remote/accepted.json"
landing 7
assert_eq "a landed commit without the stamp's base in its history: 3" "$RC" 3
assert_has "saying so" "$OUT" "the stamp's base 0123456 is not in its history"
lb_stamp docs-only "$(git hash-object -t tree /dev/null)" "$LB_BASE"
landing 7
assert_eq "a stamp for another tree than the merged head's: 1, not accredited" "$RC" 1
assert_has "saying so" "$OUT" "this checkout holds no stamp that acceptance names"
assert_no "raising no alarm" "$LOG" "norma/landed"
lb_stamp docs-only "$LANDING_TREE" "$LB_BASE"
git push -q --no-verify -f "$LB_REMOTE" "$LB_BASE:refs/heads/master"
git update-ref refs/remotes/origin/master "$LB_BASE"
LAND_ENV="HEAD_SHA=local BASE_REMOTE=$LB_REMOTE MERGE_RACE=1"
landing 7 me/site#3
assert_eq "a merge combined with what landed in between exits 3" "$RC" 3
assert_has "a failure status on the commit it landed as" "$LOG" \
  "api -X POST repos/me/app/statuses/$(cat "$R/gh.log.merged" 2>/dev/null) -f state=failure -f context=norma/landed -f description=#7: landed tree $(git --git-dir="$LB_REMOTE" rev-parse "$(cat "$R/gh.log.merged" 2>/dev/null)^{tree}" | cut -c1-7) is not the verified $(echo "$LANDING_TREE" | cut -c1-7)"
assert_has "after merging" "$LOG" "pr merge 7 -R me/app"
assert_has "saying the tree that landed is not the verified one" "$OUT" "something landed on master between the check and the merge, and the two were combined unverified - verify master now"
assert_has "naming the verified tree" "$OUT" "not the verified $LANDING_TREE"
assert_has "and the companion it did not merge" "$OUT" "me/site#3 was not merged"
BRANCH_ONLY=""
rm -rf "$R.remote"
done_repo
fi # part 3
if part 4; then
# Mode B with the real gate: the base's gate still sources the branch's config.sh,
# so a branch could try to lower what its change requires through its own policy -
# never by writing .harness/stamp by hand. Every attempt below is a real gate run.
# The base hands every harness path it can to the agent - HARNESS_LAND_FIXED_PATHS=all.
# $1, when given, is a line the base's config.sh ends with.
lb_real() {
  new_repo; with_land; with_gate; with_run
  printf 'gh.log*\nland.*\n.harness/\n' >> .git/info/exclude
  mkdir -p docs/harness
  printf '### Landing\n\nLanding: agent\n' > docs/harness/mandatory-steps.md
  printf 'HARNESS_LAND_VERIFY=local\nHARNESS_LAND_FIXED_PATHS=all\n' >> scripts/harness/config.sh
  [ -z "${1:-}" ] || { mkdir -p tools && echo 'POLICY=1' > tools/policy.sh && echo "$1" >> scripts/harness/config.sh; }
  git add -A && git commit -qm base --no-verify
  LB_REMOTE="$R.remote/me/app.git"
  mkdir -p "$R.remote/me" && git init -q --bare "$LB_REMOTE"
  git remote set-url origin "$LB_REMOTE"
  git push -q origin master --no-verify
  git fetch -q origin && git symbolic-ref refs/remotes/origin/HEAD refs/remotes/origin/master
  git switch -q -c feature
  mkdir -p src && echo a > src/a.ts && git add -A && git commit -qm change --no-verify
  BRANCH_ONLY=1
}
# The branch's config.sh, appended to and committed, then verified as $@ says.
lb_policy() {
  printf '%s\n' "$1" >> "${LB_POLICY_FILE:-scripts/harness/config.sh}"
  git add -A && git commit -qm policy --no-verify
  shift
  gate "$@"
}
LB_FAKE='if [ "${1:-}" = --explain ]; then echo "harness: --explain - the change against $(printf "%.7s" "$VERIFY_AUTH"); nothing runs and nothing is recorded"; echo "harness: selection: docs-only - declared: every changed path is on the default branch'"'"'s HARNESS_DOCS_ONLY_PATHS"; exit_ok; fi'
lb_real
gate --full
LAND_ENV="HEAD_SHA=local BASE_REMOTE=$LB_REMOTE FILES=src/a.ts"
landing 7
assert_eq "control: a change that leaves the policy alone, verified --full, is the agent's to land" "$RC" 0
assert_has "on local evidence" "$OUT" "accepted on local evidence"
gate src/a
landing 7
assert_eq "control: the base's gate, with no selector, requires the full suite of it" "$RC" 1
assert_has "so a named run is refused" "$OUT" "requires the full suite of me/app#7"
# (a) config.sh answers --explain itself - a fake docs-only, against the right base.
# --docs-only is refused before config.sh is sourced, so the stamp is a named run.
lb_policy "$LB_FAKE" src/a
assert_eq "(a) the gate runs the named target" "$RC" 0
LAND_ENV="HEAD_SHA=local BASE_REMOTE=$LB_REMOTE FILES=src/a.ts,scripts/harness/config.sh"
landing 7
assert_eq "(a) a config.sh that answers --explain itself is the owner's to land, whatever HARNESS_LAND_FIXED_PATHS hands over" "$RC" 1
assert_has "(a) as a change to the gate's own policy" "$OUT" "is the owner's to land: it touches scripts/harness/config.sh"
assert_no "(a) merging nothing" "$LOG" "pr merge"
landing --owner 7
assert_eq "(a) only the owner's word lands it - the evidence it shows is what that config.sh says" "$RC" 0
rm -rf "$R.remote"; done_repo
# (b) config.sh runs no tests and passes: a real --full stamps a suite that ran nothing.
# It lowers what the stamp's tests mean, not what the change requires.
lb_real
lb_policy 'harness_test_all() { :; }' --full
assert_eq "(b) a --full that runs nothing passes" "$RC" 0
LAND_ENV="HEAD_SHA=local BASE_REMOTE=$LB_REMOTE FILES=src/a.ts,scripts/harness/config.sh"
landing 7
assert_eq "(b) a config.sh that runs no tests is the owner's to land" "$RC" 1
assert_has "(b) as a change to the gate's own policy" "$OUT" "it touches scripts/harness/config.sh"
rm -rf "$R.remote"; done_repo
# (c) the lists that say what needs tests: the branch's own cannot narrow them.
lb_real
set_list HARNESS_CODE_PATHS spec
git add -A && git commit -qm narrow --no-verify
gate --docs-only
assert_eq "(c) a branch that drops src from its code paths cannot verify it --docs-only" "$RC" 2
gate src/a
LAND_ENV="HEAD_SHA=local BASE_REMOTE=$LB_REMOTE FILES=src/a.ts,scripts/harness/config.sh"
landing --owner 7
assert_eq "(c) and even the owner's land requires the base's bar of it" "$RC" 1
assert_has "(c) the full suite, from the base's lists" "$OUT" "requires the full suite of me/app#7"
rm -rf "$R.remote"; done_repo
# (d) a file the base's config.sh sources, which the branch can change: no harness
# path, so the path rule never sees it.
lb_real '. ./tools/policy.sh'
LB_POLICY_FILE=tools/policy.sh lb_policy "$LB_FAKE" src/a
LAND_ENV="HEAD_SHA=local BASE_REMOTE=$LB_REMOTE FILES=src/a.ts,tools/policy.sh"
landing 7
assert_eq "(d) a file the base's config.sh sources, answering --explain itself, is the owner's to land" "$RC" 1
assert_has "(d) saying why" "$OUT" "is the owner's to land: scripts/harness/config.sh on"
assert_no "(d) merging nothing" "$LOG" "pr merge"
rm -rf "$R.remote"; done_repo
# (e) land reads the base's config.sh from an empty directory, so the file it
# sources is never the branch's run inside land: not to claim the owner's word...
lb_real '. ./tools/policy.sh'
LB_POLICY_FILE=tools/policy.sh lb_policy "AS_OWNER=1
$LB_FAKE" src/a
LAND_ENV="HEAD_SHA=local BASE_REMOTE=$LB_REMOTE FILES=src/a.ts,tools/policy.sh"
landing 7
assert_eq "(e) a sourced file that sets AS_OWNER inside land is not the owner's word" "$RC" 1
assert_has "(e) the base's config.sh cannot be read from an empty directory" "$OUT" "fails when evaluated, so its settings are not known"
assert_no "(e) merging nothing" "$LOG" "pr merge"
rm -rf "$R.remote"; done_repo
# ...nor to switch land out of mode B, to no CI at all.
lb_real '. ./tools/policy.sh'
LB_POLICY_FILE=tools/policy.sh lb_policy 'HARNESS_LAND_VERIFY=""; HARNESS_LAND_NO_CI="**"' src/a
LAND_ENV="HEAD_SHA=local BASE_REMOTE=$LB_REMOTE FILES=src/a.ts,tools/policy.sh"
landing 7
assert_eq "(e) a sourced file that turns mode B off inside land changes nothing" "$RC" 1
assert_no "(e) merging nothing either" "$LOG" "pr merge"
rm -rf "$R.remote"; done_repo
# (f) an include the empty directory does not reach - behind a test, or inside a
# function - is read from the base's text: the owner's, under mode B.
lb_real 'if [ -f tools/policy.sh ]; then . ./tools/policy.sh; fi'
LB_POLICY_FILE=tools/policy.sh lb_policy "$LB_FAKE" src/a
LAND_ENV="HEAD_SHA=local BASE_REMOTE=$LB_REMOTE FILES=src/a.ts,tools/policy.sh"
landing 7
assert_eq "(f) a conditional include in the base's config.sh is the owner's to land" "$RC" 1
assert_has "(f) saying why" "$OUT" "holds a ., source or eval command"
assert_no "(f) merging nothing" "$LOG" "pr merge"
rm -rf "$R.remote"; done_repo
# Every shape a word can start in, each inside a function body so the empty
# directory still gets to the end and only the text check can refuse it: the
# `case $1 in a) . x` shape has no separator the old pattern knew, and neither do
# `if/elif/while/until . x`, `! . x`, `X=1 . x`, `command . x`, `builtin source x`,
# a backtick include or one whose path is on the next line. $1 is the label.
for lb_case in \
  'plain function|harness_select() { . ./tools/policy.sh; }' \
  'newline body|harness_test_all() {
  . tools/policy.sh
  :
}' \
  'case arm|harness_select() { case $1 in *) . ./tools/policy.sh;; esac; }' \
  'if condition|harness_test_all() { if . ./tools/policy.sh; then :; fi; }' \
  'elif condition|harness_select() { if :; then :; elif . ./x; then :; fi; }' \
  'while condition|harness_select() { while . ./x; do :; done; }' \
  'until condition|harness_select() { until . ./x; do :; done; }' \
  'negated|harness_select() { ! . ./x; }' \
  'backticks|harness_select() { lb_x=`. ./tools/policy.sh`; }' \
  'assignment prefix|harness_select() { X=1 . ./x; }' \
  'command|harness_select() { command . ./x; }' \
  'builtin|harness_select() { builtin source ./x; }' \
  'continuation|harness_select() {
  case $1 in
    *) .\
      ./tools/policy.sh ;;
  esac
}'; do
  lb_what=${lb_case%%|*}
  lb_fn=${lb_case#*|}
  lb_real "$lb_fn"
  gate --full
  LAND_ENV="HEAD_SHA=local BASE_REMOTE=$LB_REMOTE FILES=src/a.ts"
  landing 7
  assert_eq "(f) $lb_what: an include inside a function is the owner's to land, even on a full run" "$RC" 1
  assert_has "(f) $lb_what: refused by the text check" "$OUT" "holds a ., source or eval command"
  rm -rf "$R.remote"; done_repo
done
# The pattern is read from core/land, not copied, so the control tests the one
# land uses. It must leave norma's own config.sh and every profile alone: a false
# match would hand this repository's own pull requests to the owner.
CI_FN=$(sed -n '/^conf_includes() {$/,/^}$/p' "$HOME_DIR/core/land")
assert_has "the land section can read conf_includes" "$CI_FN" "grep -Eq"
ci_hits=""
for ci_own in "$HOME_DIR/scripts/harness/config.sh" "$HOME_DIR"/profiles/*.sh; do
  if ( conf=$(cat "$ci_own"); eval "$CI_FN"; conf_includes ); then
    ci_hits="$ci_hits ${ci_own##*/}"
  fi
done
assert_eq "control: the text check matches nothing in norma's own config.sh or profiles" "$ci_hits" ""
BRANCH_ONLY=""
# A value of HARNESS_LAND_VERIFY land does not know is refused, never read as ci.
new_repo; with_land
echo 'HARNESS_LAND_VERIFY=remote' >> scripts/harness/config.sh
LAND_ENV="HEAD_SHA=local"
landing 7
assert_eq "an unknown HARNESS_LAND_VERIFY is refused" "$RC" 2
assert_has "naming it" "$OUT" "land: HARNESS_LAND_VERIFY must be local, ci or unset, not 'remote'"
assert_no "merging nothing" "$LOG" "pr merge"
done_repo
rm -rf "$FAKE_BIN"

# Who lands is read by this, not by an agent interpreting the loop's prose at the
# moment it wants to merge. Only one exact line says agent; every doubt is owner.
# And it is read from the default branch as origin has it: the branch asking to be
# merged is the one place that cannot be trusted to say who may merge it.
new_repo; with_land
who() {
  set +e
  OUT=$(sh scripts/harness/land --landing 2>"$R/who.err"); RC=$?
  ERR=$(cat "$R/who.err")
  set -e
}
# commits the loop to master and points origin/HEAD at it, as a clone would
landing_doc() {
  mkdir -p docs/harness
  printf '# Loop\n\n%b\n' "$1" > docs/harness/mandatory-steps.md
  git add docs/harness/mandatory-steps.md && git commit -qm loop --no-verify
  git update-ref refs/remotes/origin/master HEAD
  git symbolic-ref refs/remotes/origin/HEAD refs/remotes/origin/master
}
who
assert_eq "--landing reads a repository with no default branch on origin as owner" "$OUT" "owner"
assert_has "and says how to give it one" "$ERR" "git remote set-head origin -a"
landing_doc 'No such section here.'; who
assert_eq "reads a loop without the section as owner" "$OUT" "owner"
landing_doc '### Landing\n\nLanding: owner'; who
assert_eq "reads Landing: owner as owner" "$OUT" "owner"
assert_eq "without complaint" "$ERR" ""
landing_doc '### Landing\n\nLanding: agent\n\nWho merges.'; who
assert_eq "reads exactly Landing: agent under the heading as agent" "$OUT" "agent"
assert_eq "and exits 0 either way" "$RC" "0"
landing_doc '### Landing\n\nLanding: agent\r'; who
assert_eq "a file saved with CRLF endings reads the same" "$OUT" "agent"
for odd in 'Landing: Agent' 'Landing: agent # maybe' 'Landing: agent ' 'Landing:agent' 'Landing: agents' 'Who merges.'; do
  landing_doc "### Landing\n\n$odd"; who
  assert_eq "reads '$odd' as owner" "$OUT" "owner"
  assert_has "and says it could not read it: '$odd'" "$ERR" "cannot read"
done
landing_doc '### Landing\n\nLanding: agent\n\n### Landing\n\nLanding: agent'; who
assert_eq "reads two Landing sections as owner, even when both say agent" "$OUT" "owner"
assert_has "and says why" "$ERR" "2 Landing sections"
landing_doc 'Landing: agent\n\n### Landing\n\nLanding: owner'; who
assert_eq "a Landing line anywhere but under the heading counts for nothing" "$OUT" "owner"
landing_doc '### Landing\n\nLanding: owner\n\n```\nLanding: agent\n```'; who
assert_eq "nor does one further down the section" "$OUT" "owner"
landing_doc '### Landing\n\nLanding: owner'
git switch -q -c feature
printf '### Landing\n\nLanding: agent\n' > docs/harness/mandatory-steps.md
git commit -qam "grant myself the merge" --no-verify
who
assert_eq "a branch that rewrites the line does not grant itself the merge" "$OUT" "owner"
assert_has "and is told the default branch decides" "$ERR" "origin/master decides"
git switch -q master
landing_doc '### Landing\n\nLanding: agent'
git switch -q feature
git checkout -q master -- docs/harness/mandatory-steps.md
printf '### Landing\n\nLanding: owner\n' > docs/harness/mandatory-steps.md
who
assert_eq "and the default branch's agent stands while the branch says otherwise" "$OUT" "agent"
set +e; OUT=$(sh scripts/harness/land --landing extra 2>&1); RC=$?; set -e
assert_eq "--landing takes nothing else" "$RC" "2"
done_repo

fi # part 4
rm -rf "$FAKE_BIN"
fi # want land
if want install; then
# ---------------------------------------------------------- the installer ----
echo ""
echo "norma install"

new_repo
mkdir -p src && echo '{}' > package.json
OUT=$("$NORMA" install --profile node)
assert_has "install points at the setup interview" "$OUT" "harness-setup/SKILL.md"
assert_file "vendors the gate" scripts/harness/verify
assert_file "vendors the run context beside it" scripts/harness/run
assert_eq "executable, because the gate and the adapters call it" \
  "$([ -x scripts/harness/run ] && echo yes)" "yes"
assert_file "vendors the land script" scripts/harness/land
assert_eq "executable too, because the loop tells agents to run it" \
  "$([ -x scripts/harness/land ] && echo yes)" "yes"
assert_file "writes a config from the profile" scripts/harness/config.sh
assert_file "vendors the hook" .githooks/pre-commit
assert_file "vendors the merge hook git would otherwise skip" .githooks/pre-merge-commit
assert_eq "executable too, or git never runs it" \
  "$([ -x .githooks/pre-merge-commit ] && echo yes)" "yes"
assert_file "vendors run-task as a real directory" .agents/skills/run-task/SKILL.md
# auto-run-task is a delta over run-task: it delegates every stage to that file by
# path, so shipping one without the other leaves a procedure pointing at nothing.
assert_file "vendors the autonomous variant beside it" .agents/skills/auto-run-task/SKILL.md
assert_file "vendors the setup interview" .agents/skills/harness-setup/SKILL.md
# The procedure behind step 5 of the loop. Vendored like the rest, because the
# project owns the commands but not the method.
assert_file "vendors the runtime verification procedure" .agents/skills/runtime-verification/SKILL.md
assert_file "and the architecture reference" .agents/skills/architecture-guidelines/references/backend.md
# start-project is the one skill that is not vendored: it runs before the
# project exists, and once it has finished run-task is the skill that matters.
assert_nofile "does not vendor start-project" .agents/skills/start-project
assert_file "creates the loop template" docs/harness/mandatory-steps.md
assert_file "creates the adoption map template" docs/harness/architecture-rules.md
assert_file "creates AGENTS.md" AGENTS.md
assert_eq "points CLAUDE.md at it" "$(readlink CLAUDE.md)" "AGENTS.md"
assert_eq "arms the hook path" "$(git config --get core.hooksPath)" ".githooks"
assert_has "AGENTS.md carries the block" "$(cat AGENTS.md)" "harness:begin"
assert_has "and points at the loop entry point" "$(cat AGENTS.md)" "run-task"
assert_eq "the claude symlink stays inside the repo" "$(readlink .claude/skills/run-task)" "../../.agents/skills/run-task"
assert_has "the loop template names the one exception to its final stop" \
  "$(cat docs/harness/mandatory-steps.md)" "auto-run-task"
assert_has "and the AGENTS.md block tells an agent when that variant applies" \
  "$(cat AGENTS.md)" "auto-run-task"

git add -A >/dev/null 2>&1
# --no-verify on purpose: this test is about the installer, and the hook it just
# installed correctly refuses a commit on the default branch without a stamp.
git commit -qm harness --no-verify
"$NORMA" install --profile node >/dev/null
assert_eq "installing twice changes nothing" "$(git status --porcelain | wc -l | tr -d ' ')" "0"
done_repo

new_repo
echo '{}' > package.json
"$NORMA" install --profile node >/dev/null
echo "# MINE" > scripts/harness/config.sh
echo "# MY LOOP" > docs/harness/mandatory-steps.md
"$NORMA" install --profile node >/dev/null
assert_eq "an existing config.sh is never overwritten" "$(cat scripts/harness/config.sh)" "# MINE"
assert_eq "nor are the project's own documents" "$(cat docs/harness/mandatory-steps.md)" "# MY LOOP"
done_repo
# REVIEW.md holds the project's review decisions, so it is written once, at the
# root, and from then on it is the project's - an install over an existing one,
# even one with no trailing newline, must not change a byte of it.
new_repo
echo '{}' > package.json
"$NORMA" install --profile node >/dev/null
assert_file "install writes the review decisions at the root" REVIEW.md
assert_has "as a template still to be filled" "$(cat REVIEW.md)" "TODO(harness)"
done_repo

new_repo
echo '{}' > package.json
printf '# Our review\n\nMoney is never a float.' > REVIEW.md
cp REVIEW.md "$R.review"
OUT=$("$NORMA" install --profile node)
if cmp -s REVIEW.md "$R.review"; then ok "install leaves an existing REVIEW.md byte-identical"; else no "install leaves an existing REVIEW.md byte-identical" "$(cat REVIEW.md)"; fi
assert_has "and says it is the project's" "$OUT" "= REVIEW.md (kept, yours)"
rm -f "$R.review"
done_repo

# A dangling symlink fails -e, and copying through it would write wherever it
# points - outside the repository.
new_repo
echo '{}' > package.json
ln -s "$R.outside" REVIEW.md
"$NORMA" install --profile node >/dev/null 2>&1
assert_nofile "install never writes through a dangling REVIEW.md link" "$R.outside"
assert_eq "and leaves the link as it was" "$(readlink REVIEW.md)" "$R.outside"
done_repo

# Every write install and upgrade make follows a symlink - cp, chmod, `>`, `>>`,
# and any write into a directory reached through one. A link that dangles or
# leaves the repository must stop the run with nothing written outside, whichever
# helper the write goes through. Each case below reaches a different one.
refused_outside() {
  assert_eq "$1: refused" "$RC" 2
  assert_has "$1: saying why" "$OUT" "refusing to write $2"
  assert_eq "$1: nothing written outside the repository" "$(ls -A "$R.out" 2>/dev/null)" ""
}

new_repo
echo '{}' > package.json
"$NORMA" install --profile node >/dev/null
mkdir -p "$R.out"
rm scripts/harness/verify
ln -s "$R.out/verify" scripts/harness/verify
set +e; OUT=$("$NORMA" upgrade --force 2>&1); RC=$?; set -e
refused_outside "an owned file that is a dangling link out" scripts/harness/verify
rm -rf "$R.out"
done_repo

new_repo
echo '{}' > package.json
mkdir -p "$R.out"
ln -s "$R.out" scripts
set +e; OUT=$("$NORMA" install --profile node 2>&1); RC=$?; set -e
refused_outside "an owned file under a directory linked out" scripts/harness/verify
rm -rf "$R.out"
done_repo

new_repo
echo '{}' > package.json
mkdir -p "$R.out" docs
ln -s "$R.out" docs/harness
set +e; OUT=$("$NORMA" install --profile node 2>&1); RC=$?; set -e
refused_outside "a project template under a directory linked out" docs/harness/mandatory-steps.md
rm -rf "$R.out"
done_repo

new_repo
echo '{}' > package.json
mkdir -p "$R.out"
ln -s "$R.out" .agents
set +e; OUT=$("$NORMA" install --profile node 2>&1); RC=$?; set -e
refused_outside "a vendored skill under a directory linked out" .agents/skills/
rm -rf "$R.out"
done_repo

new_repo
echo '{}' > package.json
mkdir -p "$R.out"
ln -s "$R.out/agents.md" AGENTS.md
set +e; OUT=$("$NORMA" install --profile node 2>&1); RC=$?; set -e
refused_outside "AGENTS.md as a dangling link out" AGENTS.md
rm -rf "$R.out"
done_repo

new_repo
echo '{}' > package.json
mkdir -p "$R.out"
ln -s "$R.out/gitignore" .gitignore
set +e; OUT=$("$NORMA" install --profile node 2>&1); RC=$?; set -e
refused_outside ".gitignore as a dangling link out" .gitignore
rm -rf "$R.out"
done_repo

# A link that stays inside the repository is written through as before, and a
# dangling CLAUDE.md is replaced, never followed.
new_repo
echo '{}' > package.json
mkdir -p "$R.out" config
: > config/gitignore
ln -s config/gitignore .gitignore
ln -s "$R.out/claude.md" CLAUDE.md
set +e; OUT=$("$NORMA" install --profile node 2>&1); RC=$?; set -e
assert_eq "a link that stays inside the repository is not refused" "$RC" 0
assert_has "and is written through" "$(cat config/gitignore)" ".harness/"
assert_eq "a dangling CLAUDE.md link is replaced by the one to AGENTS.md" "$(readlink CLAUDE.md)" "AGENTS.md"
assert_eq "and nothing is written where it pointed" "$(ls -A "$R.out")" ""
rm -rf "$R.out"
done_repo

# git and the review read the exact name. A review.md in another case, on disk or
# only in the index, must not get a REVIEW.md beside it - on a case-insensitive
# checkout that would land on top of it.
for how in disk tracked; do
  new_repo
  echo '{}' > package.json
  printf 'ours\n' > review.md
  if [ "$how" = tracked ]; then git add review.md; git commit -qm review --no-verify; rm review.md; fi
  OUT=$("$NORMA" install --profile node 2>&1)
  assert_eq "install writes no REVIEW.md beside a review.md ($how)" \
    "$(ls -a | grep -x 'REVIEW.md' || true)" ""
  assert_has "and says why ($how)" "$OUT" "REVIEW.md in another case"
  [ "$how" = tracked ] || assert_eq "and the project's file keeps its content" "$(cat review.md)" "ours"
  done_repo
done

new_repo
echo '{}' > package.json
printf '# My rules\n\nSomething mine above.\n' > AGENTS.md
"$NORMA" install --profile node >/dev/null
assert_has "existing AGENTS.md content is preserved" "$(cat AGENTS.md)" "Something mine above."
assert_has "and the block is appended" "$(cat AGENTS.md)" "Verification gate"
before=$(cat AGENTS.md)
"$NORMA" install --profile node >/dev/null
assert_eq "re-injecting the block is idempotent" "$(cat AGENTS.md)" "$before"
done_repo

new_repo
echo '{}' > package.json
printf '# Mine\n\n## Harness\n\nMy own harness notes, with run-task and scripts/harness/verify.\n' > AGENTS.md
"$NORMA" install --profile node >/dev/null
assert_eq "an existing Harness section is left alone" "$(grep -c '^## Harness' AGENTS.md)" "1"
assert_has "with its own content intact" "$(cat AGENTS.md)" "My own harness notes"
done_repo

fi # want install
if want profiles; then
echo ""
echo "the stack profiles"

# Every profile must be valid sh and satisfy the contract the gate enforces at
# startup, or `install` hands the project a config that refuses to run.
# The gate's own pattern reader, read from core/verify rather than copied.
PR_FN=$(sed -n '/^path_regex() {$/,/^}$/p' "$HOME_DIR/core/verify")
assert_has "the profiles section can read path_regex" "$PR_FN" "paste -sd"
for prof in "$HOME_DIR"/profiles/*.sh; do
  pname=$(basename "$prof" .sh)
  if sh -n "$prof" 2>/dev/null; then ok "$pname is valid sh"; else no "$pname is valid sh" "sh -n failed"; fi
  pmissing=""
  for fn in HARNESS_CODE_PATHS harness_gates harness_test_selected harness_test_all; do
    grep -q "^$fn" "$prof" || pmissing="$pmissing $fn"
  done
  if [ -z "$pmissing" ]; then ok "$pname satisfies the config contract"; else no "$pname satisfies the config contract" "missing:$pmissing"; fi
  # The hook reads the lists with sed: evaluated, each must say what it says
  # literally.
  plit=$(sed -n 's/^HARNESS_CODE_PATHS="\(.*\)"$/\1/p' "$prof")
  peval=$(run() { :; }; . "$prof"; printf '%s' "$HARNESS_CODE_PATHS")
  assert_eq "$pname sets HARNESS_CODE_PATHS literally" "$peval" "$plit"
  # A dependency manifest or a toolchain pin outside the code paths is no code to
  # --docs-only, the selector or a reuse across a moved base: since 0.31.1 every
  # profile sets HARNESS_FULL_PATHS, not just suggests it, and literally too.
  pfull=$(sed -n 's/^HARNESS_FULL_PATHS="\(.*\)"$/\1/p' "$prof")
  pfeval=$(run() { :; }; . "$prof"; printf '%s' "${HARNESS_FULL_PATHS-}")
  case $pfull in
    ''|*'$'*|*'`'*) no "$pname sets a literal HARNESS_FULL_PATHS" "${pfull:-none}" ;;
    *) assert_eq "$pname sets a literal HARNESS_FULL_PATHS" "$pfeval" "$pfull" ;;
  esac
  # And the gate can read it - path_regex does not escape [ or ], and a pattern it
  # cannot read makes every new project of that stack refuse - and it fires on a
  # lockfile or manifest of the stack, matched as full_triggers matches.
  case $pname in
    django) psample=requirements/base.txt ;; dotnet) psample=src/App/App.csproj ;;
    elixir) psample=apps/core/mix.exs ;; flutter) psample=packages/ui/pubspec.yaml ;;
    go) psample=go.sum ;; gradle) psample=app/gradle.lockfile ;;
    java-maven) psample=core/pom.xml ;; laravel) psample=composer.lock ;;
    next) psample=package-lock.json ;; node) psample=packages/a/package.json ;;
    pnpm-turbo) psample=pnpm-lock.yaml ;; python) psample=uv.lock ;;
    ruby) psample=Gemfile.lock ;; rust) psample=crates/x/Cargo.toml ;;
    swift) psample=Package.resolved ;; terraform) psample=envs/prod/.terraform.lock.hcl ;;
    *) psample="" ;;
  esac
  prx=$(eval "$PR_FN"; path_regex "$pfull")
  set +e; printf '' | grep -Ei "^($prx)\$" >/dev/null 2>&1; prc=$?; set -e
  if [ $prc -le 1 ]; then ok "$pname's HARNESS_FULL_PATHS is readable by the gate"; else no "$pname's HARNESS_FULL_PATHS is readable by the gate" "grep exit $prc"; fi
  if [ -n "$psample" ] && printf '%s\n' "$psample" | grep -Eiq "^($prx)\$"; then ok "$pname's HARNESS_FULL_PATHS fires on $psample"; else no "$pname's HARNESS_FULL_PATHS fires on a lockfile or manifest" "${psample:-no sample for this profile}"; fi
  if printf 'docs/guide.md\n' | grep -Eiq "^($prx)\$"; then no "$pname's HARNESS_FULL_PATHS leaves documentation alone" "docs/guide.md matches"; else ok "$pname's HARNESS_FULL_PATHS leaves documentation alone"; fi
done

# Every name detection can emit must have a profile behind it, or install dies
# on a repository it claimed to recognise.
for dname in $(sed -n '/^detect_profile()/,/^}/p' "$HOME_DIR/bin/norma" | sed -n 's/.*then echo \([a-z0-9-]\{1,\}\)$/\1/p'); do
  assert_file "detection can emit '$dname', and it has a profile" "$HOME_DIR/profiles/$dname.sh"
done

# One marker per repository, so each row exercises its own branch of the ladder.
for pair in pubspec.yaml:flutter Cargo.toml:rust go.mod:go mix.exs:elixir \
            Package.swift:swift pom.xml:java-maven build.gradle.kts:gradle \
            thing.csproj:dotnet artisan:laravel Gemfile:ruby manage.py:django \
            next.config.mjs:next pnpm-workspace.yaml:pnpm-turbo package.json:node \
            pyproject.toml:python main.tf:terraform; do
  marker=${pair%%:*}
  expect=${pair##*:}
  new_repo
  : > "$marker"
  OUT=$("$NORMA" install --dry-run)
  assert_has "detects $expect from $marker" "$OUT" "profile: $expect"
  done_repo
done

new_repo
printf '[package]\nname = "thing"\n' > Cargo.toml
echo '{}' > package.json
OUT=$("$NORMA" install --dry-run --profile node)
assert_has "an explicit --profile wins over detection" "$OUT" "profile: node"
done_repo

# The founding commit of a new project predates its toolchain: there is nothing
# the gate could run yet, so it is made with the hook overridden for that one
# command. That only works while install arms the hook through core.hooksPath
# rather than by writing into .git/hooks - and it must leave it armed.
new_repo
echo '{}' > package.json
"$NORMA" install --profile node >/dev/null
git add -A >/dev/null 2>&1
git -c core.hooksPath=.git/hooks commit -qm founding
assert_eq "a founding commit lands with the hook overridden once" "$(git log --oneline | wc -l | tr -d ' ')" "2"
assert_eq "and the hook is still armed afterwards" "$(git config --get core.hooksPath)" ".githooks"
assert_nofile "install never writes into .git/hooks" .git/hooks/pre-commit
echo change >> README.md
git add README.md
set +e
git commit -qm second >/dev/null 2>&1; RC=$?
set -e
assert_eq "so the commit right after it is refused" "$RC" 1
done_repo

fi # want profiles
if want start; then
echo ""
echo "norma start"

# `start` is the front door of a project that does not exist: it runs outside a
# repository, and its only job is to leave a note every agent reads on the way in.
NS=$(mktemp -d)
OUT=$(cd "$NS" && "$NORMA" start nuevo 2>&1)
assert_file "start creates the directory it is given" "$NS/nuevo/AGENTS.md"
assert_eq "and points CLAUDE.md at the note" "$(readlink "$NS/nuevo/CLAUDE.md")" "AGENTS.md"
assert_has "the note carries the procedure's absolute path" "$(cat "$NS/nuevo/AGENTS.md")" \
  "$HOME_DIR/skills/start-project/SKILL.md"
assert_has "and the human is told what to do next" "$OUT" "tell it what you want to build"
set +e
OUT=$(cd "$NS/nuevo" && "$NORMA" start 2>&1); RC=$?
set -e
assert_eq "it refuses where a project has already started" "$RC" 2
assert_has "and says what to use instead" "$OUT" "harness-setup"
rm -rf "$NS"

NS=$(mktemp -d)
(cd "$NS" && "$NORMA" start >/dev/null)
assert_file "with no argument it uses the current directory" "$NS/AGENTS.md"
rm -rf "$NS"

fi # want start
if want skills; then
echo ""
echo "the skill library"

# A skill directory whose frontmatter name does not match it is invisible: the
# name is what an agent matches a request against, not the path it was found at.
for sk in "$HOME_DIR"/skills/*/; do
  sname=$(basename "$sk")
  if [ -f "$sk/SKILL.md" ]; then
    assert_eq "$sname declares its own name" "$(sed -n 's/^name: *//p' "$sk/SKILL.md" | head -1)" "$sname"
  else
    no "$sname has a SKILL.md" "missing"
  fi
done

# The Agent Skills specification allows six top-level frontmatter fields, and its
# reference validator rejects a skill with any other; a version or an author goes
# under metadata instead.
for sk in "$HOME_DIR"/skills/*/; do
  [ -f "$sk/SKILL.md" ] || continue
  sname=$(basename "$sk")
  extra=$(awk 'NR == 1 && $0 == "---" { f = 1; next } f && $0 == "---" { exit } f' "$sk/SKILL.md" |
    sed -n 's/^\([A-Za-z_-]*\):.*/\1/p' |
    grep -vxE 'name|description|license|compatibility|metadata|allowed-tools' || true)
  assert_eq "$sname uses only the frontmatter fields the spec allows" "$extra" ""
done

# Everything VENDORED_SKILLS names must exist, or install ships fewer skills than
# doctor counts from the same list.
for vs in $(sed -n 's/^VENDORED_SKILLS="\(.*\)"$/\1/p' "$HOME_DIR/bin/norma"); do
  assert_file "VENDORED_SKILLS names '$vs', and it is there" "$HOME_DIR/skills/$vs/SKILL.md"
done

# The loop used to end at "document", so closing the phase in the roadmap and
# archiving the change happened in a second branch after the merge - a branch, a
# review and a gate run each time, and a default branch carrying code whose delta
# specs had never been applied.
rt=$(cat "$HOME_DIR/skills/run-task/SKILL.md")
assert_has "run-task closes the change before handing over" "$rt" "## 8. Close the change"
assert_has "and by closing the phase where the roadmap describes it" "$rt" "roadmap"
assert_has "then verifying again, because an archive rewrites files" "$rt" "**re-run the gate**"
assert_has "the loop's last stage is still the human's" "$rt" "## 9. Hand over"

# The run context opens where the task first has a name the repository agrees
# with, and closes AFTER the archive. The opening end is asserted here; the
# closing one, and its place after the archive, by the loop below - one assertion
# per end, and the ordering is what the pair exists to protect.
assert_has "run-task opens the run context on the branch stage" "$rt" "scripts/harness/run start"
# Closing before the archive means the archive moves the summary and every link
# to it is written against a path that stops existing.
for doc in "$HOME_DIR/skills/run-task/SKILL.md" "$HOME_DIR/templates/mandatory-steps.md"; do
  arch=$(grep -n 'openspec-archive-change/SKILL.md' "$doc" | head -1 | cut -d: -f1)
  cl=$(grep -n 'scripts/harness/run close' "$doc" | head -1 | cut -d: -f1)
  if [ -n "$arch" ] && [ -n "$cl" ] && [ "$cl" -gt "$arch" ]; then
    ok "$(basename "$(dirname "$doc")")/$(basename "$doc") closes the run after the archive"
  else
    no "$(basename "$doc") closes the run after the archive" "archive at line ${arch:-?}, close at line ${cl:-?}"
  fi
done
# The block injected into a consumer's AGENTS.md is how an agent that reads by
# path learns the command exists at all. A skill nobody is told about is vendored
# and invisible, which is the failure the markers were added to stop.
assert_has "the AGENTS.md block names the run context" \
  "$(cat "$HOME_DIR/templates/agents-section.md")" "scripts/harness/run start"
# Who merges is the project's decision, so it lives in the template the project
# owns, as one line a skill can read - and the safe answer is the one it ships
# with. That it is one line is asserted here; that it ships as `owner`, by the
# scenario below, which reads it through land and fails on any other answer.
ms=$(cat "$HOME_DIR/templates/mandatory-steps.md")
assert_eq "exactly once, so there is one answer to read" \
  "$(grep -c '^Landing: ' "$HOME_DIR/templates/mandatory-steps.md")" "1"
assert_has "and names the command that does it" "$ms" "scripts/harness/land <pr>"
assert_has "and the one that reads the line, so nobody reads it by eye" "$ms" "scripts/harness/land --landing"
# The template mentions both values in its own prose; the reader must still find
# exactly one line, the shipped one, and complain about nothing.
new_repo; with_land; mkdir -p docs/harness
cp "$HOME_DIR/templates/mandatory-steps.md" docs/harness/mandatory-steps.md
git add docs && git commit -qm loop --no-verify
git update-ref refs/remotes/origin/master HEAD
git symbolic-ref refs/remotes/origin/HEAD refs/remotes/origin/master
assert_eq "land --landing reads the shipped template as owner" "$(sh scripts/harness/land --landing 2>&1)" "owner"
sed -i.bak 's/^Landing: owner$/Landing: agent/' docs/harness/mandatory-steps.md
git commit -qam agent --no-verify; git update-ref refs/remotes/origin/master HEAD
assert_eq "and the shipped template with its line set to agent as agent" "$(sh scripts/harness/land --landing 2>/dev/null)" "agent"
done_repo
assert_has "and what the other answer commits the agent to" "$ms" "Landing: agent"
assert_has "including when an agent must stop trying" "$ms" "attempts at the same failure"
assert_no "and no longer reserves every merge for the human" "$ms" "Merging, deploying and publishing stay with the human"
# The block is refreshed on every upgrade, including in projects whose template
# predates the line. It has to read their silence as the safe answer.
ag=$(cat "$HOME_DIR/templates/agents-section.md")
assert_has "the AGENTS.md block points an agent at that line" "$ag" "Landing:"
assert_has "through the command that reads it" "$ag" "scripts/harness/land --landing"
assert_has "and reads a template without it as the owner's" "$ag" "no such line"
assert_no "and no longer says merging is never the agent's" "$ag" "merging, deploying and"
assert_has "update-docs names the roadmap, which no diff points at" \
  "$(cat "$HOME_DIR/skills/update-docs/SKILL.md")" "roadmap entry"
# A review that read two thirds of the diff reads exactly like one that read all
# of it, and ends on the same verdict. The file checklist and the counts in the
# output are the only thing that makes the difference visible.
adv=$(cat "$HOME_DIR/skills/adversarial-review/SKILL.md")
assert_has "adversarial-review accounts for every file in the change" "$adv" "## 1. Map the change"
assert_has "closing each one as reviewed or skipped for a stated reason" "$adv" "skipped with a concrete"
assert_has "and reporting the coverage beside the verdict" "$adv" "Open with the coverage line"
# The pass that judges the findings shares an author with them, so left to its
# own taste it drops the ones it is least able to judge. The asymmetry and the
# protected subjects are what stop that.
assert_has "it fact-checks its findings before reporting them" "$adv" "## 4. Fact-check your own findings"
assert_has "dropping one only on the two grounds the diff can prove" "$adv" "exactly two grounds"
assert_has "and never on the subjects where being wrong costs most" "$adv" "Never drop a finding"
# Unsupervised, "make it green" is the dominant failure, and every road to it
# ends with the check passing. The removed lines are where it shows.
assert_has "it attacks a bar lowered to get to green" "$adv" "**A weakened bar.**"
assert_has "reading the removed lines, not only the added ones" "$adv" "**removed** lines"
assert_has "and blocks a loosening nobody justified" "$adv" "loosening it always does"
# A reviewer that re-reads the whole change every round re-raises what it already
# raised, and a change can spend fifty passes fixing what the last fix broke. Later
# rounds read the diff, and findings are named by class. The cap itself - three
# rounds, or the project's budget with tiers on - is held by the normative
# inventory below, which folds the whole sentence, so a reword of it fails there.
assert_has "later review rounds read only what changed since the last" "$adv" "**Every later round reviews only what changed since the last one**"
assert_has "recording what each round reviewed so the next can diff it" "$adv" "git stash create"
assert_has "naming the class of a finding, not only the instance" "$adv" "**Name the class, not only the instance.**"
assert_has "a defect the change did not write is reported apart and never blocks" "$adv" "**Pre-existing**, apart from the rest"
assert_has "and is counted on its own" "$adv" "pre_existing=<n>"
# Working code still rests on calls nobody asked for - a data shape, a timeout
# bumped until the case passed - and the diff never flags them. The review lists
# them, judges each, and reads an empty list on real work as not having looked.
assert_has "the review audits the decisions the change took on its own" "$adv" "**Decisions nobody made.**"
assert_has "where green is not a verdict on a decision" "$adv" "\"It works\" is not a verdict"
assert_has "and an empty list on real work is a finding" "$adv" "An empty list on nontrivial work"
assert_has "it attacks a test that cannot fail for the reason it names" "$adv" "**Tests that cannot fail for their reason.**"
# The method lives in the skill and the decisions in the project's REVIEW.md. The
# skill reads them from the default branch, so a change cannot lower the bar it
# is judged by, and it scales by tier without dropping the rules every tier keeps.
assert_has "adversarial-review reads the project's REVIEW.md" "$adv" '`REVIEW.md`, at the repository root, when there is one.'
assert_has "from the default branch, so a change cannot relax what judges it" "$adv" "git show origin/HEAD:REVIEW.md"
assert_has "and REVIEW.md can add rules, never remove them" "$adv" "adds to these rules, never removes from them"
assert_has "it takes the minimum tier from land when there is a pull request" "$adv" "scripts/harness/land --tier <pr>"
# Before a pull request exists the skill must not keep its own copy of land's
# lists, which drifted from them once already: it reads them where land keeps them.
assert_has "before one, it reads land's own list of the harness's paths" "$adv" "every other path in \`HARNESS_OWN_PATHS\` there"
assert_has "and of the agents' files, which are never quick" "$adv" "anything in \`AGENT_FILES\` there"
assert_has "a REVIEW.md it cannot read is not a missing one" "$adv" "**could not be read**"
assert_has "with the command that fixes it" "$adv" "remote set-head origin -a"
assert_has "a lowered guarantee blocks even when it is justified" "$adv" "**A lowered guarantee blocks**, justified or not"
assert_has "a quick review is one focused pass" "$adv" "**one focused pass**"
assert_has "on regressions, requirements and the floor" "$adv" "**regressions**"
assert_has "with no dimension checklist" "$adv" "No dimension checklist."
assert_has "a deep review adds code-auditing" "$adv" "- **Deep** - standard, plus \`.agents/skills/code-auditing/SKILL.md\`"
for rule in "**No style.**" "**No duplicate of a tool.**" '**No hypothesis without `file:line` and a scenario.**' \
            "**Pre-existing apart.**" "**A speculative refactor never blocks.**"; do
  assert_has "every tier keeps the rule: $rule" "$adv" "$rule"
done
ev="$HOME_DIR/skills/adversarial-review/references/evals.md"
assert_file "the review ships how to evaluate it" "$ev"
assert_has "the skill points at it" "$adv" "references/evals.md"
evt=$(cat "$ev")
for field in '`id`' '`fix`' '`class`' '`rule`' '`severity`'; do
  assert_has "an eval case records $field" "$evt" "| $field |"
done
assert_has "cases are replayed at the tree before the fix" "$evt" "fix~1"
assert_has "in a repository that does not hold the fix" "$evt" "A new repository that holds only the history up to the end of the range"
assert_has "by a reviewer that has not seen the case" "$evt" "**fresh reviewer**"
assert_has "with clean pull requests as controls" "$evt" "A **control**"
assert_has "measuring recall and false positives" "$evt" "**False positives**"
assert_has "and wrong blockings" "$evt" "**Wrong blockings**"
assert_has "asking first whether a machine could catch the class" "$evt" "**Can a deterministic check catch this class?**"
# The template is decisions only: it points at the config.sh lists rather than
# repeating them, ships the one blocking class norma depends on, and leaves the
# rest to the interview.
rv=$(cat "$HOME_DIR/templates/REVIEW.md")
assert_has "the REVIEW.md template is still to be filled" "$rv" "TODO(harness)"
assert_has "it names a lowered guarantee as blocking" "$rv" "**A lowered guarantee**"
assert_has "and points at config.sh for the tiers" "$rv" "reviewed deep or quick, is set in"
assert_no "without repeating their values" "$rv" "PATHS="
# The project owns this file and nothing ever updates it, so norma's behaviour
# written into it would go stale in every consumer.
assert_no "the template states no norma behaviour" "$rv" "norma upgrade"
assert_no "nor how the review reads it" "$rv" "default branch"
assert_eq "and stays short, decisions and no method" \
  "$([ "$(wc -l < "$HOME_DIR/templates/REVIEW.md")" -le 60 ] && echo short)" "short"
hs_text=$(cat "$HOME_DIR/skills/harness-setup/SKILL.md")
assert_has "harness-setup interviews for REVIEW.md" "$hs_text" "### Round 6 - what the review decides here (\`REVIEW.md\`)"
assert_has "and gives one to a project installed before it existed" "$hs_text" "templates/REVIEW.md"
guide=$(cat "$HOME_DIR/skills/architecture-guidelines/SKILL.md")
assert_has "a regression test is seen failing once" "$guide" "**See it fail once.**"
assert_has "checking the revert actually took" "$guide" "the red counts equal the green"
assert_has "and the shapes of false confidence are named" "$guide" "**The mock does the work.**"
# Asking well: a guess is said to be one, a question carries a proposed answer,
# and a nod to a summary is not agreement with the guess inside it.
enrich=$(cat "$HOME_DIR/skills/enrich-task/SKILL.md")
assert_has "enrich-task lists its assumptions by where they came from" "$enrich" "least sure first"
assert_has "asks each question with the answer it would take" "$enrich" "each with the answer you"
assert_has "and every guess is asked, never carried on unasked" "$enrich" "Every assumption marked as a guess is"
assert_has "and does not take a nod for an answer" "$enrich" "ask about the least sure assumption"
startp=$(cat "$HOME_DIR/skills/start-project/SKILL.md")
assert_has "start-project marks its guesses when it plays back" "$startp" "so their eye goes to the guesses"
assert_has "plays back what is out" "$startp" "the way out, and what is out"
assert_has "and passes no checkpoint on a vague yes" "$startp" "**A vague yes is not a yes.**"
# Rule 5 keeps code from reaching a schema that does not exist yet; the converse
# - a migration removing what running code still reads - is split in two.
backend=$(cat "$HOME_DIR/skills/architecture-guidelines/references/backend.md")
assert_has "a migration never removes what running code still reads" "$backend" "**Never let a migration remove what running code still reads or writes.**"
assert_has "the expand step still reads the old shape" "$backend" "writes both and still reads the old"
assert_has "the moved data is checked before anything is dropped" "$backend" "returns zero"
assert_has "a rollback still reads current data" "$backend" "still writes both, so a rollback"
assert_has "each step waits for every instance and the rollback target" "$backend" "every running instance and the rollback target are at"
assert_has "and a NOT NULL on an existing column has its own path" "$backend" "counted to"
assert_has "and the drop travels after the code that stopped using it" "$backend" "cannot travel with step 4"
assert_has "the key ideas say it too" "$backend" "expands, then contracts."
assert_has "run-task hands over the decisions it took, least sure first" "$(cat "$HOME_DIR/skills/run-task/SKILL.md")" "least confident first"
assert_has "auto-run-task logs the decisions nobody asked about" "$(cat "$HOME_DIR/skills/auto-run-task/SKILL.md")" "**Decisions nobody asked about.**"
# The reviewer keeps every finding it cannot refute, by design; an author who then
# fixes everything grows the change one cheap-looking fix at a time. Each finding
# ends in a state the next round judges, and the size of the change is watched.
rt_rev=$(sed -n '/^## 6. Review/,/^## 7. Document/p' "$HOME_DIR/skills/run-task/SKILL.md")
answers=$(sed -n "/^## Answering the findings - the author's part/,\$p" "$HOME_DIR/skills/adversarial-review/SKILL.md")
assert_has "the author answers every finding: fixed" "$answers" "- **Fixed**"
assert_has "disputed, with evidence" "$answers" "- **Disputed**"
assert_has "or deferred" "$answers" "- **Deferred**"
assert_has "and an answer is not a closure" "$answers" "a finding you disputed or deferred is still open"
assert_has "agreeing to end the loop is refused" "$answers" "**Do not accept a finding to end the loop.**"
assert_has "the author measures the size of the change before and after, in run-task's review stage" "$rt_rev" "git diff --shortstat"
assert_has "and a change the fixes grew is cut first" "$rt_rev" "for what to cut"
assert_has "the review's answers point the author back at it" "$(printf '%s' "$answers" | tr -s '[:space:]' ' ')" \
  '**Watch the size** after each round of fixes, as "Review" in `.agents/skills/run-task/SKILL.md` says'
assert_has "a review that did not run is no verdict" "$rt_rev" "is not a verdict"
assert_has "adversarial-review says what unresolved counts" "$adv" "\`unresolved\` is what the round"
assert_has "including what the author disputed or deferred" "$adv" "disputed or deferred, until a round"
assert_has "and judges the author's answers rather than taking them" "$adv" "claims to check against"
auto_rev=$(sed -n '/^## The review, with nobody to run it fresh/,/^## Reporting honestly/p' "$HOME_DIR/skills/auto-run-task/SKILL.md")
assert_has "auto-run-task treats a review that failed as no review" "$auto_rev" "did not review"
assert_has "and logs the findings it did not fix" "$(cat "$HOME_DIR/skills/auto-run-task/SKILL.md")" "**Findings not fixed.**"
# land takes minutes. An agent whose turn ends while it runs in the background is
# not woken when it fails, so the red check or the conflict it stops on is never
# handled - the run ends when land does.
auto_land=$(sed -n '/^4\. \*\*Land it or stop at it/,/^If there is no remote/p' "$HOME_DIR/skills/auto-run-task/SKILL.md")
assert_has "auto-run-task stays with land until it exits" "$auto_land" "the run ends when \`land\` does"
assert_has "in the background only where the agent is woken" "$auto_land" "background command ends"
assert_has "and so does the loop template" "$(cat "$HOME_DIR/templates/mandatory-steps.md")" "stays with it until"
assert_has "only where the agent is woken" "$(cat "$HOME_DIR/templates/mandatory-steps.md")" "agent is woken"
assert_has "and a second failed review stops the loop" "$rt_rev" "A second failure"
# The owner takes a pull request back with an "Owner review" comment, and the
# agents write with the same account: an agent never writes that line, never edits
# or deletes a comment it did not write, and says it wrote every comment it posts.
commit_md=$(cat "$HOME_DIR/skills/commit/SKILL.md")
assert_has "commit opens every comment with who wrote it" "$commit_md" "> 🤖 **Agent comment**"
assert_has "naming the model only when known" "$commit_md" "rather than guess"
assert_has "nor editing a comment it did not write" "$commit_md" "**Never edit or delete a comment you did not write.**"
assert_has "and a pull request opens with the problem" "$commit_md" "one to three plain sentences"
assert_has "auto-run-task holds the agent to the same" "$(cat "$HOME_DIR/skills/auto-run-task/SKILL.md")" "Never begin a comment with \`Owner review\`"
assert_has "and names it among the owner's reasons" "$auto_land" "starts \`Owner review\`"
assert_has "and stops at the pull request when land finds one" "$auto_land" "is not a failure to fix"
assert_has "and the loop template" "$(cat "$HOME_DIR/templates/mandatory-steps.md")" "with a first line that starts \`Owner review\`"
assert_no "which no longer just sends it to the background" "$(cat "$HOME_DIR/templates/mandatory-steps.md")" "in the background, once it is open"
# Unsupervised, the archive has to travel inside the pull request: there is no
# second branch because there is nobody to remember it.
auto=$(cat "$HOME_DIR/skills/auto-run-task/SKILL.md")
assert_has "auto-run-task delivers after closing, not instead of it" "$auto" "### Stage 9 - Deliver"
# openspec-archive-change stops to ask three times, and unsupervised nobody
# answers. "Archive without syncing" is the plausible wrong pick: it leaves the
# specs describing a system that no longer exists, and looking finished.
assert_has "and answers the prompts the archive stops on" "$auto" "### Stage 8 - Close the change"
assert_has "syncing the delta specs rather than archiving past them" "$auto" "Archive without syncing"
# Archiving MOVES the change folder, so the log the pull request links is no
# longer where it was written - and a dead link to it is the same as no log.
assert_has "and links the autonomy log where the archive left it" "$auto" "changes/archive/"
assert_has "run-task says the reports move with the change" \
  "$(cat "$HOME_DIR/skills/run-task/SKILL.md")" "moves the change folder"
assert_has "the loop template makes closing the change binding too" \
  "$(cat "$HOME_DIR/templates/mandatory-steps.md")" "close the change"

# Skills reference each other by path. A path naming a skill nobody installs is a
# dead end at the worst moment - `auto-run-task` is nothing but such references.
# openspec-* are the exception: the openspec tool vendors those, not norma.
refs=$(grep -rho '\.agents/skills/[a-z0-9-]*' "$HOME_DIR"/skills/ | sed 's|.*/||' | sort -u)
vendored=$(sed -n 's/^VENDORED_SKILLS="\(.*\)"$/\1/p' "$HOME_DIR/bin/norma")
for r in $refs; do
  case $r in openspec-*|"") continue ;; esac
  found=0
  for v in $vendored; do [ "$v" = "$r" ] && found=1; done
  if [ "$found" -eq 1 ]; then
    ok "the '$r' a skill points at is a skill install ships"
  else
    no "the '$r' a skill points at is a skill install ships" "not in VENDORED_SKILLS"
  fi
done

# Every pointer resolves. A skill or a template that names another file, or a
# section of one, sends the agent there at the stage that needs it - and since
# 0.29.0 most rules live in one owner with pointers elsewhere, so a dead pointer
# is a rule the agent never reads. Paths are mapped from where an installed
# project has them to where this repository keeps them. A section is named as
# "Heading" in `path` - the form docs/03-skills.md asks for.
pointer_target() {
  case $1 in
    ../../*) pointer_target "${1#../../}" ;;
    .agents/skills/openspec-*) ;;
    .agents/skills/*) printf '%s/skills/%s' "$HOME_DIR" "${1#.agents/skills/}" ;;
    docs/harness/*) printf '%s/templates/%s' "$HOME_DIR" "${1#docs/harness/}" ;;
    scripts/harness/verify|scripts/harness/run|scripts/harness/land)
      printf '%s/core/%s' "$HOME_DIR" "${1#scripts/harness/}" ;;
  esac
}
heading_in() {
  awk -v t="$2" '/^#+ / { h = $0; sub(/^#+ +/, "", h); sub(/^[0-9]+\. /, "", h); if (h == t) f = 1 } END { exit !f }' "$1"
}
# A markdown anchor is a heading as GitHub slugs it.
anchor_in() {
  awk -v a="$2" '/^#+ / { h = tolower($0); sub(/^#+ +/, "", h); gsub(/[^a-z0-9 _-]/, "", h); gsub(/ /, "-", h); if (h == a) f = 1 } END { exit !f }' "$1"
}
# Item N of the section headed T: the line that opens it, or nothing.
item_in() {
  awk -v t="$2" -v n="$3" '
    /^#+ / { h = $0; lvl = index(h, " ") - 1; sub(/^#+ +/, "", h); sub(/^[0-9]+\. /, "", h)
             if (on && lvl <= on) exit; if (h == t) { on = lvl; next } }
    on && index($0, n ". ") == 1 { print; exit }' "$1"
}
# A pointer to a step or an item by number says nothing about what it expects to
# find there, so the test records it: renumbering the template, or the items of
# a stage, must not silently send the agent somewhere else. A new numbered
# pointer fails until it has a line here.
step_title() {
  case $1 in
    4) echo "Verification gate" ;;
    9) echo "Stop" ;;
  esac
}
item_title() {
  case $1 in
    "Stage 9 - Deliver instead of hand over|4") echo "**Land it or stop at it" ;;
  esac
}
for doc in "$HOME_DIR"/skills/*/SKILL.md "$HOME_DIR"/skills/*/references/*.md "$HOME_DIR"/templates/*.md; do
  name=${doc#"$HOME_DIR"/}
  for p in $(grep -oE '\.agents/skills/[a-z0-9-]+/[A-Za-z0-9_./-]*|docs/harness/[a-z0-9-]+\.md|scripts/harness/[a-z]+' "$doc" | sed 's/\.*$//' | sort -u); do
    target=$(pointer_target "$p")
    [ -n "$target" ] || continue
    assert_file "$name points at $p, which exists" "$target"
  done
  case $doc in */references/*) continue ;; esac
  # Relative links: only the ones a reader of the vendored copy can follow.
  # An anchor must name a heading of the file it links, or of this one.
  for link in $(grep -oE '\]\([^): <]+\)' "$doc" | sed 's/^](//; s/)$//' | sort -u); do
    p=${link%%#*}
    if [ -z "$p" ]; then
      target=$doc
    else
      target=$(pointer_target "$p")
      [ -n "$target" ] || target=$(dirname "$doc")/$p
      assert_file "$name links $p, which exists" "$target"
    fi
    case $link in
      *'#'*)
        if [ -f "$target" ] && anchor_in "$target" "${link#*#}"; then
          ok "$name links #${link#*#}, a heading of ${p:-itself}"
        else
          no "$name links #${link#*#}, a heading of ${p:-itself}" "no heading there slugs to it"
        fi ;;
    esac
  done
  flat_doc=$(tr -s '[:space:]' ' ' < "$doc")
  while IFS= read -r ref; do
    [ -n "$ref" ] || continue
    title=$(printf '%s' "$ref" | sed 's/^"\(.*\)" in `.*`$/\1/')
    p=$(printf '%s' "$ref" | sed 's/^".*" in `\(.*\)`$/\1/')
    target=$(pointer_target "$p")
    if [ -n "$target" ] && heading_in "$target" "$title"; then
      ok "$name points at \"$title\" in $p, which is a heading there"
    else
      no "$name points at \"$title\" in $p, which is a heading there" "no such heading in ${target:-an unmapped path}"
    fi
  done <<SECTIONS
$(printf '%s\n' "$flat_doc" | grep -o '"[^"]*" in `[^`]*`' | sort -u)
SECTIONS
  while IFS= read -r n; do
    [ -n "$n" ] || continue
    st=$(step_title "$n")
    if [ -n "$st" ] && grep -q "^## Step $n - $st" "$HOME_DIR/templates/mandatory-steps.md"; then
      ok "$name points at step $n of the loop template, which is still '$st'"
    else
      no "$name points at step $n of the loop template, which is still '${st:-?}'" "no '## Step $n - ${st:-<no title recorded in step_title>}' heading"
    fi
  done <<STEPS
$(printf '%s\n' "$flat_doc" | grep -oE 'step [0-9]+ of `docs/harness/mandatory-steps.md`|`docs/harness/mandatory-steps.md` step [0-9]+' |
  sed 's/[^0-9]*\([0-9]*\)[^0-9]*$/\1/' | sort -u)
STEPS
  while IFS= read -r ref; do
    [ -n "$ref" ] || continue
    n=$(printf '%s' "$ref" | sed 's/^step \([0-9]*\) of .*/\1/')
    title=$(printf '%s' "$ref" | sed 's/^step [0-9]* of "\(.*\)" in `.*`$/\1/')
    p=$(printf '%s' "$ref" | sed 's/^.*" in `\(.*\)`$/\1/')
    want=$(item_title "$title|$n")
    target=$(pointer_target "$p")
    got=$([ -n "$target" ] && item_in "$target" "$title" "$n" || :)
    case "$got" in
      "$n. ${want:-<no title recorded in item_title>}"*)
        ok "$name points at item $n of \"$title\", which is still '$want'" ;;
      *) no "$name points at item $n of \"$title\", which is still '${want:-?}'" "found '${got:-nothing}' in ${target:-an unmapped path}" ;;
    esac
  done <<ITEMS
$(printf '%s\n' "$flat_doc" | grep -oE 'step [0-9]+ of "[^"]*" in `[^`]*`' | sort -u)
ITEMS
done

# The normative inventory. 0.29.0 gave each rule of the loop one owner, and the
# other files point at it instead of repeating it - so a rule deleted from its
# owner is deleted everywhere. These are the rules whose loss would let an agent
# through something the harness exists to stop. Whitespace is folded, so
# rewrapping a paragraph passes; rewording a rule fails, on purpose.
while IFS='|' read -r owner rule; do
  [ -n "$owner" ] || continue
  assert_has "$owner keeps: $rule" "$(tr -s '[:space:]' ' ' < "$HOME_DIR/$owner")" "$rule"
done <<'INVENTORY'
skills/auto-run-task/SKILL.md|Never `git commit --no-verify`, and never edit `scripts/harness/verify`, `.githooks/pre-commit` or `scripts/harness/config.sh` to make a run pass.
skills/auto-run-task/SKILL.md|Never delete, skip, `xfail`, `@Ignore` or loosen an assertion in a test that fails because of your change.
skills/auto-run-task/SKILL.md|**Never write an evidence event by hand**
skills/adversarial-review/SKILL.md|**Never record or post counts a review did not produce.**
skills/adversarial-review/SKILL.md|**Three rounds is the cap** - with `HARNESS_REVIEW_TIERS=on`, the cap is `HARNESS_REVIEW_MAX_ROUNDS` in `config.sh` (3 when unset), and `land` counts the rounds from the verdicts posted.
core/land|HARNESS_REVIEW_MAX_ROUNDS the round budget, 3 when unset.
skills/adversarial-review/SKILL.md|A blocking finding is never deferred
skills/adversarial-review/SKILL.md|An answer is not a closure: closing a finding is the review's call.
skills/adversarial-review/SKILL.md|Never defer one or set it aside on your own.
skills/adversarial-review/SKILL.md|Whatever the rules above give, a change touching authentication, credentials, permissions, payments or personal data is reviewed at **deep**.
skills/adversarial-review/SKILL.md|**Run this in a fresh session with a different model from the one that wrote the code** - deliberately, not when it is convenient
skills/run-task/SKILL.md|reviewed in another - deliberately on a different model -
skills/run-task/SKILL.md|**Run it in a fresh session with a different model from the one that wrote the code** - deliberately, not when it is convenient
skills/run-task/SKILL.md|**Watch the size.** Note the size of the change before the first review and again after each round of fixes - `git diff --shortstat` against the base
skills/run-task/SKILL.md|**STOP.** Put those questions to the user and wait.
skills/run-task/SKILL.md|**STOP.** Show the user the task list before writing code.
skills/run-task/SKILL.md|**STOP HERE.** Report to the user:
skills/run-task/SKILL.md|Do not commit, push, open a pull request, publish, merge (but see below) or deploy. When the user approves, and only then, follow
skills/run-task/SKILL.md|A review that timed out, failed or came back without a verdict is not a verdict: run it again. A second failure stops the loop here
skills/run-task/SKILL.md|**When the last allowed round still blocks, stop**
skills/run-task/SKILL.md|`--owner` is never yours to pass unless the user told you, in this conversation, to land that pull request.
skills/run-task/SKILL.md|`land --owner <pr> ...` when the line said `agent` and the change made it the owner's
skills/auto-run-task/SKILL.md|a floor guard that finds the bar lowered or cannot check it - which is why the checkout matters
skills/auto-run-task/SKILL.md|starts `Owner review`, whatever its verdict
templates/mandatory-steps.md|It is idempotent on the same branch, and **refuses** while a run from another branch is still open
templates/agents-section.md|the summary it produces is committed with the change
skills/run-task/SKILL.md|Never edit the `Landing:` line to change the answer.
skills/run-task/SKILL.md|Never write the real `.env`
skills/auto-run-task/SKILL.md|### Stop and ask - the only reasons
skills/auto-run-task/SKILL.md|1. **The answer changes what gets built, not how.**
skills/auto-run-task/SKILL.md|2. **The phase cannot be done without changing something outside it**
skills/auto-run-task/SKILL.md|3. **It needs something only the human has**
skills/auto-run-task/SKILL.md|4. **It is destructive or irreversible**
skills/auto-run-task/SKILL.md|5. **The harness itself is what is blocking**
skills/auto-run-task/SKILL.md|6. **Two attempts at the same failure both failed.** Not three.
skills/auto-run-task/SKILL.md|A review whose last allowed round still blocks is this reason too
skills/auto-run-task/SKILL.md|7. **The phase looks wrong or already done**
skills/auto-run-task/SKILL.md|Nothing else qualifies.
skills/auto-run-task/SKILL.md|3. **Do not open the pull request.**
skills/auto-run-task/SKILL.md|**`owner` - which is anything `--landing` does not print as `agent`: stop at the open pull request.**
skills/auto-run-task/SKILL.md|Never pass `land --owner`
skills/auto-run-task/SKILL.md|never merge the pull request by any other route than the one stage 9 allows
templates/mandatory-steps.md|exactly `Landing: agent` is `agent`; anything else - another word or case, a comment after it - is `owner`.
templates/mandatory-steps.md|Never ask the human to run the tests.
templates/mandatory-steps.md|It **refuses to run without a test target**
templates/mandatory-steps.md|**refuses the moment it sees a path that needs tests**
core/land|Everything else prints `owner`, saying why on stderr.
core/run|A task run is not an agent session.
core/run|Close it first:
core/verify|Not a refusal: justify each
skills/run-task/SKILL.md|Do not benchmark, compare old and new behaviour, or repeat a check that already passed on the same content
skills/run-task/SKILL.md|**The exception is explicit**: a bug that is hard to reproduce, or a risky change - a migration, stored data, security
skills/run-task/SKILL.md|Apply every fix of the round first, then verify once
skills/adversarial-review/SKILL.md|**A finding is evidence to weigh, not an order.**
skills/adversarial-review/SKILL.md|Another agent's objection does not by itself stop the work or change its course
skills/adversarial-review/SKILL.md|**No second run of the gate.**
skills/auto-run-task/SKILL.md|**Nobody will answer questions.**
skills/auto-run-task/SKILL.md|**Aim for about 90 minutes**
skills/auto-run-task/SKILL.md|It is a target, not a limit
skills/auto-run-task/SKILL.md|### Another agent's objection is not on that list either
skills/runtime-verification/SKILL.md|**Exercise each path once.**
skills/run-task/SKILL.md|This trims repetition, never a step: the gate, the runtime verification and the review all still run.
skills/adversarial-review/SKILL.md|A blocking finding you dispute stays open until a round closes it, and a change that is "not safe to commit" is not delivered.
skills/adversarial-review/SKILL.md|If that run turns red, what the fix changes is reviewed before delivery.
skills/adversarial-review/SKILL.md|A stamp that is missing, or does not hold the content under review, is **should fix** at least
skills/auto-run-task/SKILL.md|a blocking finding you dispute stays open until a round closes it, and nothing is delivered before that.
skills/auto-run-task/SKILL.md|never a reason to cut a test, a verification step, the review or a task
skills/auto-run-task/SKILL.md|**Hand a subagent the paths of the files that hold its rules, not your summary of them.**
skills/auto-run-task/SKILL.md|A restriction it passes on from the human
templates/agents-section.md|This trims repetition, never a step: the gate, the runtime verification and the review all still run.
templates/agents-section.md|nothing is delivered on a "not safe to commit" verdict. The gate, the hook, `land` and the human still bind.
templates/agents-section.md|**Verification budget:**
templates/agents-section.md|**Think independently of other agents:**
skills/commit/SKILL.md|Never `git add -A` or `git add .`
skills/commit/SKILL.md|**Never begin a comment with `Owner review`**
INVENTORY

# And every file that gave a rule away keeps a pointer to the owner, saying when
# to read it - "Every pointer resolves" above proves the target exists.
rt_flat=$(tr -s '[:space:]' ' ' < "$HOME_DIR/skills/run-task/SKILL.md")
auto_flat=$(tr -s '[:space:]' ' ' < "$HOME_DIR/skills/auto-run-task/SKILL.md")
assert_has "run-task sends the author to the review's answers before answering" "$rt_flat" \
  'Before answering its findings, read "Answering the findings - the author'"'"'s part" in `.agents/skills/adversarial-review/SKILL.md`'
assert_has "and to the review's output before posting a verdict" "$rt_flat" \
  'Before posting, read "Output" in `.agents/skills/adversarial-review/SKILL.md`'
assert_has "and to the round cap the review owns" "$rt_flat" '"Rounds" in `.agents/skills/adversarial-review/SKILL.md`'
assert_has "and to auto-run-task's landing step before running land" "$rt_flat" \
  'before running `land`, read step 4 of "Stage 9 - Deliver instead of hand over" in `.agents/skills/auto-run-task/SKILL.md`'
assert_has "and to the gate's contract before choosing targets" "$rt_flat" \
  'step 4 of `docs/harness/mandatory-steps.md` and the usage `scripts/harness/verify` prints. Read that step before choosing the targets'
assert_has "and says run start is idempotent, and why it refuses" "$rt_flat" \
  'It is idempotent on the same branch, so a resumed session just runs it again. It refuses while a run from another branch is still open - close that one first, or this task'"'"'s evidence lands under somebody else'"'"'s identity.'
assert_has "and points at the run context's owner for what a run is" "$rt_flat" \
  'is in the header of `scripts/harness/run`; read it when you need to know what a run records'
assert_has "auto-run-task sends the author to the review's answers too" "$auto_flat" \
  'before answering the findings read "Answering the findings - the author'"'"'s part" in `.agents/skills/adversarial-review/SKILL.md`'
assert_has "and to the review's output before posting" "$auto_flat" \
  'Before posting, read "Output" in `.agents/skills/adversarial-review/SKILL.md`'
assert_has "and to the round cap the review owns" "$auto_flat" '"Rounds" in `.agents/skills/adversarial-review/SKILL.md`'
assert_has "and runtime-verification to the budget run-task owns" \
  "$(tr -s '[:space:]' ' ' < "$HOME_DIR/skills/runtime-verification/SKILL.md")" '"Verification budget" in `.agents/skills/run-task/SKILL.md`'
# A model named in an instruction is stale at the next release, and the skills run
# under every agent.
assert_eq "no skill or template tells an agent which Claude model to use" \
  "$(grep -rliwE 'opus|sonnet|haiku|fable' "$HOME_DIR"/skills/*/SKILL.md "$HOME_DIR"/templates || :)" ""
# Agent- and machine-specific shortcuts are not portable instructions.
assert_no "run-task names no agent's shortcut" "$rt_flat" "/opsx:"
assert_no "nor a tool only some machines have" "$rt_flat" "tgrep"

# Starting a task on a dirty or stale branch costs the whole loop: the diff the
# review reads is not the change, and the gate vouches for somebody else's work.
# The hook refuses the default branch, which is the only one of these it can see.
assert_has "run-task checks the tree before it writes anything" \
  "$rt" "### Before the first edit"
assert_has "including a branch that is behind the base" "$rt" "behind the base"
assert_has "and work in the tree that is not this task's" "$rt" "not part of this task"

# A red gate, a red test or a review finding used to go straight back to an edit:
# stage 6 said "fix what it finds, then re-run stage 5" and nothing in between said
# what kind of wrong it was. Editing the implementation is right for exactly one of
# the four, and the expensive mistakes - loosening the check, re-running unchanged,
# inventing a capability nobody planned - are the other three mistaken for it.
assert_has "run-task classifies a failure before retrying it" \
  "$rt" "### When it comes back red"
assert_has "quoting the evidence that decided the classification" "$rt" "quote the line"
assert_has "only one of the four justifies editing the implementation" \
  "$rt" "only one of the four"
assert_has "a check that is wrong is fixed against the spec, never loosened" \
  "$rt" "never by deleting it"
assert_has "a missing capability goes back to the plan instead" "$rt" "work, not a retry"
assert_has "and a retry that changed nothing is not a retry" "$rt" "Never re-run unchanged"
# The compounding half, and the reason this repository keeps a reason beside every
# refusal: a failure that keeps coming back has to stop being retried and become a
# test, a gate or a line in the documents.
assert_has "a failure seen before is a gap, not another attempt" \
  "$rt" "becomes infrastructure"
# Unsupervised runs stage 5 exactly as written, so the classification has to reach
# the log that stands in for the human who would have read it.
assert_has "auto-run-task logs which of the four a failure was" \
  "$auto" "which of the four"
# Two classifications in sibling skills read as rivals unless one says how they
# compose: CI decides whose failure it is, stage 5 decides what is broken.
assert_has "the CI triage hands its own diff's failures to that classification" \
  "$auto" "When it comes back red"

# "Two attempts then escalate" treated a flake and a real regression the same, so
# a flake burned both attempts, and a base branch that was already red invited a
# fix that travels in this pull request - against this file's own limit of never
# working outside the phase.
assert_has "auto-run-task classifies a CI failure before reacting to it" \
  "$auto" "Caused by this change"
assert_has "a flake is retried and does not spend an attempt" "$auto" "does not spend"
assert_has "and a base branch that is already red is not this run's to fix" \
  "$auto" "Already red on the base branch"

# A real run hit HTTP 429 from its model provider - a request-rate cap, then a
# concurrency cap - and the agent translated that into "my budget is exhausted",
# then used the invented budget to justify ending the phase with 22 of 45 tasks
# undone. None of the seven escalation reasons covers a provider refusing you, so
# it had no sanctioned category and made one up.
assert_has "a provider limit is not one of the seven reasons" \
  "$auto" "A provider refusing you is not the harness blocking you"
assert_has "it is retried, and if it persists the run is interrupted, not finished" \
  "$auto" "interrupted, not finished"
# The same run reported an estimated budget as a fact, on a plan with unlimited
# tokens. An agent cannot measure what it has left, and the skill already forbids
# reporting anything else it has not checked.
assert_has "and a self-estimated budget is never reported as a fact" \
  "$auto" "cannot measure"
# The concurrency cap was tripped by fanning out subagents. No skill here ever
# asked for that fan-out, and now none leaves the ceiling unsaid - as arithmetic,
# because the limit is the provider's number and not the harness's.
assert_has "fanning out has a ceiling derived from the provider's own limit" \
  "$auto" "minus two"
# Agnostic by construction, same rule the sibling skill is held to: the arithmetic
# may not harden into one vendor's number.
# Whole words: the provider that prompted this is a three-letter name, and a
# substring check for it matches "dominant".
for tool in deepseek nan openai anthropic gemini; do
  if printf '%s' "$auto" | grep -qiE "(^|[^a-z])$tool([^a-z]|$)"; then
    no "auto-run-task names no provider ($tool)" "found in the skill"
  else
    ok "auto-run-task names no provider ($tool)"
  fi
done

# The autonomous variant removes the three stops, so the two limits that keep an
# unsupervised run reviewable have to be stated in it, explicitly.
auto=$(cat "$HOME_DIR/skills/auto-run-task/SKILL.md")
assert_has "auto-run-task delegates the stages to run-task instead of copying them" \
  "$auto" ".agents/skills/run-task/SKILL.md"
# Who merges is the project's line, not the skill's. The skill reads it, lands only
# through land and only on `agent`, and stops at the pull request on anything else.
assert_has "auto-run-task reads the project's Landing line" "$auto" "Landing:"
assert_has "through the reader that fails closed, not by eye" "$auto" "run \`scripts/harness/land --landing <pr>\`"
assert_has "spending CI attempts once, not again through land" "$auto" "gets no third through"
assert_has "governing the companion with this repository's line" "$auto" "pass one only if this run opened it"
assert_has "and reporting a give-up as the escalation it is" "$auto" "escalation
     reason 6"
assert_has "lands only through the land script" "$auto" "scripts/harness/land <pr>"
assert_has "and never edits the line to grant itself the merge" "$auto" "Never edit the \`Landing:\`"
assert_has "taking 'leave it open' only from the human in the conversation" "$auto" "in this conversation"
assert_has "nor turns on auto-merge" "$auto" "never enable"
rt_ho=$(sed -n '/^## 9. Hand over/,/^## Reporting honestly/p' "$HOME_DIR/skills/run-task/SKILL.md")
assert_has "run-task's hand-over follows the Landing line once a pull request exists" "$rt_ho" "Landing:"
assert_has "read through land --landing too" "$rt_ho" "scripts/harness/land --landing"
assert_has "and honouring a request to leave it open" "$(printf "%s" "$rt_ho" | tr -s "[:space:]" " ")" "to leave it open, it stays open"
assert_has "and still commits nothing before the human approves" "$rt_ho" "Do not commit, push, open a pull request"
hs_r2=$(sed -n '/^### Round 2/,/^### Round 3/p' "$HOME_DIR/skills/harness-setup/SKILL.md")
assert_has "harness-setup asks who lands a pull request" "$hs_r2" "Landing:"
assert_has "proposing the owner" "$hs_r2" "Propose \`owner\`"
assert_has "and, for agent, the permission Claude Code needs to run land" "$hs_r2" "Bash(scripts/harness/land:*)"
assert_has "never writing agent without the owner's explicit word" "$hs_r2" "never write \`agent\` on your"
assert_has "asking for the permission as a separate question" "$hs_r2" "ask a **separate** question"
assert_has "and the paths CI ignores, for land" "$hs_r2" "HARNESS_LAND_NO_CI"
assert_has "and recommends cancelling superseded CI runs" "$hs_r2" "concurrency"
assert_has "harness-setup asks what warns about a vulnerable dependency" "$hs_r2" "becomes
   vulnerable, whom it warns, and how often"
assert_has "proposing what it found instead of asking from zero" "$hs_r2" "If step 1 found something, propose it"
assert_has "taking nothing for an answer" "$hs_r2" "**\"Nothing\" is a valid answer**"
assert_has "and keeping it out of the gates" "$hs_r2" "It does not go in \`harness_gates\`"
assert_has "auto-run-task records what it decided instead of asking" \
  "$auto" "reports/autonomy.md"

# Runtime verification was the one stage of the loop with no procedure behind it:
# run-task said "do the runtime verification the project requires" in a single
# line, and everything else lived in a template the PROJECT owns - so it never
# received an upgrade, and three consumers each drifted their own way.
rv=$(cat "$HOME_DIR/skills/runtime-verification/SKILL.md")
assert_has "runtime-verification decides the surface before touching anything" \
  "$rv" "Decide the surface first"
assert_has "and exercises the failure path, not only the happy one" "$rv" "failure path"
assert_has "it says what it did NOT cover" "$rv" "Not covered"
assert_has "and closes on an explicit verdict, like the adversarial pass" "$rv" "Verdict"
# Two values are not enough. A run blocked for want of a credential or a daemon
# is not a failed one, and an agent with only pass/fail to choose from reports the
# blocked case as "does not" - which sends the reviewer hunting a defect that was
# never there. Seen happening, which is why this is asserted.
assert_has "including the third outcome, a run that could not be verified at all" \
  "$rv" "could not be verified"
# An undeclared project is the common case on the first upgrade, and a skill that
# refuses until somebody edits a file norma does not own is a framework fighting
# the project. It reports the gap instead.
assert_has "an undeclared project is a finding, not a reason to skip" \
  "$rv" "TODO(harness)"
# The report has no single home: a project with OpenSpec keeps it in the change
# folder, and THIS repository has no openspec/ at all. Naming only one would make
# the skill unusable in the repository that ships it.
assert_has "the report location covers a project with OpenSpec" "$rv" "openspec/changes/"
assert_has "and one without it" "$rv" "Step 6"
# Agnostic by construction. The moment a skill names one agent's tooling it stops
# running identically under the others, which is the premise the whole harness
# rests on - instructions by path, never by an agent's shortcut.
for tool in Playwright playwright sonnet Sonnet "gh pr" MCP "/qa"; do
  if printf '%s' "$rv" | grep -qF "$tool"; then
    no "runtime-verification names no agent-specific tooling ($tool)" "found in the skill"
  else
    ok "runtime-verification names no agent-specific tooling ($tool)"
  fi
done
# The migration procedure moved out of the project-owned template and into the
# skill so it can be improved upstream. The template keeps its TODO: moving the
# procedure must not read as if the question had been answered.
assert_has "the migration procedure lives in the skill now" "$rv" "Apply it twice"
assert_has "including migrating a store that already has data" "$rv" "already has data"
assert_has "the loop template still asks the project for its own commands" \
  "$(cat "$HOME_DIR/templates/mandatory-steps.md")" "TODO(harness)"
assert_has "and reaches the procedure through the skill" \
  "$(cat "$HOME_DIR/templates/mandatory-steps.md")" "runtime-verification/SKILL.md"
# The loop has to actually call it, or the skill is shelf-ware.
assert_has "run-task reaches runtime verification through the skill" \
  "$rt" ".agents/skills/runtime-verification/SKILL.md"
# Stage 6 fixes findings and re-runs stage 5. The gate re-runs; the runtime check
# did not, so a review that changed behaviour left a report describing code that
# no longer existed.
assert_has "and re-runs it when a review finding changed behaviour" \
  "$rt" "Re-run the runtime verification"
# Unsupervised there is nobody to hand a credential over, so a verification that
# cannot run is an escalation rather than a silently skipped step. Match the
# escalation list alone: the phrase also appears in the autonomy log section
# further down, so asserting it against the whole file proved nothing at all.
esc=$(sed -n '/^### Stop and ask/,/^### How to stop/p' "$HOME_DIR/skills/auto-run-task/SKILL.md")
assert_has "unsupervised, a runtime check that cannot run escalates" \
  "$esc" "runtime verification that cannot be run"
# Without this round a new project installs a skill that looks for a declaration
# nobody was ever asked to write.
hs="$HOME_DIR/skills/harness-setup/SKILL.md"
assert_has "harness-setup asks how the project is exercised for real" \
  "$(cat "$hs")" "exercised for real"
# The heading is not the round. Assert what the round has to extract, or gutting
# its body down to a title would pass.
assert_has "including the account or fixture, and never a real credential" \
  "$(cat "$hs")" "Never a real credential"
assert_has "and whether there is a store to migrate" "$(cat "$hs")" "already has data"
# Evidence is the half deferred from the first version, and the shape matters more
# than the existence: "take a screenshot" is wrong for a CLI, where the evidence is
# the output and the exit code, and for an endpoint, where it is the response.
assert_has "the skill says what evidence a surface actually needs" \
  "$rv" "## 4. Capture what proves it"
assert_has "a screen is a still per state that matters" "$rv" "one still per state"
assert_has "a command is its real output and exit code" "$rv" "exit code"
# Video was considered and dropped on purpose. Saying so stops it being re-added
# as an obvious omission by whoever reads this next.
assert_has "and video is refused with its reason, not silently absent" \
  "$rv" "Not video"
# Evidence in the repository is evidence nobody ever deletes, and the report is a
# committed file, so it carries the filename and never this machine's paths.
assert_has "evidence is kept outside the repository" "$rv" "never inside the repository"
assert_has "and the committed report carries the name, not the path" \
  "$rv" "not the path"
# Unsupervised there is no hand-over message to put the paths in, so the evidence
# has to travel in the pull request or it does not exist for the reviewer.
assert_has "unsupervised, the evidence is attached to the pull request" \
  "$auto" "--attach"
assert_has "and an older gh that cannot attach is reported, not worked around" \
  "$auto" "do not improvise"

# One change can land on two surfaces at once - an endpoint and the screen that
# calls it - and keying the evidence off the repository instead of the surface
# gets that case wrong in exactly the repositories that have both.
assert_has "evidence is per surface, and a change can have several" \
  "$rv" "more than one surface"
# The committed report carries names, not paths, and the preferred way to capture
# is a subagent. Nothing said the subagent had to return the paths, so the one
# piece of information the pull request needs could be dropped on the way back.
assert_has "a delegated capture hands the paths back to the caller" \
  "$rv" "hand the paths back"
# Which forge a consumer is on is a project decision, and the first draft of this
# wrote `gh` in as the only path - the very thing the assertion above forbids in
# the sibling skill. A consumer on another forge got an instruction into a dead
# end, with "do not improvise" closing the exit.
assert_has "attaching evidence assumes no particular forge" \
  "$auto" "not the harness's to assume"
# gh rewrites the body reference only when it matches the attached path exactly;
# a near-miss uploads the file and leaves a dead link in the merged body.
assert_has "the body reference must match the attached path exactly" \
  "$auto" "byte for byte"
# The path is a machine path, and the pushed body may not keep one. It survives
# only if the upload failed, which is precisely when it must be taken out.
assert_has "and no machine path survives in the pushed body" \
  "$auto" "no longer carries"

# Adding a round renumbers the ones below it, and the "Write" section refers to
# one of them BY NUMBER. That back-reference can point at the wrong round with
# the whole suite still green - it did, until this test existed.
idx=$(sed -n 's/^### Round \([0-9]*\) - the index and the extras.*/\1/p' "$hs")
assert_eq "the round that decides AGENTS.md is the one the write step names" \
  "$(sed -n 's/.*only if round \([0-9]*\) said so.*/\1/p' "$hs")" "$idx"
assert_eq "and the rounds are numbered without a gap" \
  "$(sed -n 's/^### Round \([0-9]*\) .*/\1/p' "$hs" | tail -1)" "$(grep -c '^### Round ' "$hs")"
# Three documents state the count in words, and two of them are the ones nobody
# remembers to update.
rw=$(sed -n 's/.*Ask in \*\*\([a-z]*\) rounds\*\*.*/\1/p' "$hs")
assert_eq "the README agrees on how many rounds the interview has" \
  "$(sed -n 's/.*asks in \([a-z]*\) rounds.*/\1/p' "$HOME_DIR/README.md")" "$rw"
assert_eq "and so does the skill library document" \
  "$(sed -n 's/.*asks in \([a-z]*\) rounds,.*/\1/p' "$HOME_DIR/docs/03-skills.md")" "$rw"

# start-project is reached through `norma home`, because there is no repository
# to vendor it into yet - so that path has to work from anywhere.
assert_file "start-project ships with its document skeletons" \
  "$HOME_DIR/skills/start-project/references/documents.md"
NR=$(mktemp -d)
assert_eq "norma home prints the installation directory, outside any repository" \
  "$(cd "$NR" && "$NORMA" home)" "$HOME_DIR"
rm -rf "$NR"
assert_has "help offers the front door for a project that does not exist yet" \
  "$("$NORMA" help)" "norma start"

fi # want skills
if want upgrade; then
echo ""
echo "norma upgrade"

new_repo
echo '{}' > package.json
"$NORMA" install --profile node >/dev/null
echo "# MINE" > scripts/harness/config.sh
echo "broken" > scripts/harness/verify
printf '# Mine\n\n## Harness\n\nMy notes: run-task, scripts/harness/verify.\n' > AGENTS.md
rm -f scripts/harness/run scripts/harness/land .githooks/pre-merge-commit
"$NORMA" upgrade --force >/dev/null 2>&1
assert_eq "upgrade restores the gate it owns" "$(head -1 scripts/harness/verify)" "#!/bin/sh"
assert_file "and brings the run context to a project installed before it existed" \
  scripts/harness/run
assert_file "and the land script to one installed before that" scripts/harness/land
assert_file "and the merge hook to one installed before that" .githooks/pre-merge-commit
assert_eq "which git can execute" "$([ -x .githooks/pre-merge-commit ] && echo yes)" "yes"
assert_eq "and leaves config.sh alone" "$(cat scripts/harness/config.sh)" "# MINE"
assert_has "and never touches an AGENTS.md that carries no markers" "$(cat AGENTS.md)" "My notes"
assert_no "not even to append a block to it" "$(cat AGENTS.md)" "harness:begin"
done_repo

# The review decisions are the project's: upgrade neither rewrites them, even
# with --force, nor creates them in a project that has none.
new_repo
echo '{}' > package.json
"$NORMA" install --profile node >/dev/null
printf '# Our review\n\nMoney is never a float.' > REVIEW.md
cp REVIEW.md "$R.review"
"$NORMA" upgrade --force >/dev/null 2>&1
if cmp -s REVIEW.md "$R.review"; then ok "upgrade leaves REVIEW.md byte-identical, even with --force"; else no "upgrade leaves REVIEW.md byte-identical, even with --force" "$(cat REVIEW.md)"; fi
rm -f "$R.review" REVIEW.md
"$NORMA" upgrade >/dev/null 2>&1
assert_nofile "and does not create one where the project has none" REVIEW.md
done_repo

# The markers say "Managed by the norma installer". Before this, only `install`
# ever rewrote the block, so the promise was false on every upgrade: a skill
# added upstream reached Claude Code through .claude/skills and stayed invisible
# to every agent that reads AGENTS.md by path.
new_repo
echo '{}' > package.json
"$NORMA" install --profile node >/dev/null
sed -i.bak 's/^- \*\*Full procedure/- STALE MARKER TEXT\n- **Full procedure/' AGENTS.md && rm -f AGENTS.md.bak
assert_has "a marked block can go stale" "$(cat AGENTS.md)" "STALE MARKER TEXT"
OUT=$("$NORMA" upgrade 2>&1)
assert_no "upgrade refreshes the block the markers declare managed" "$(cat AGENTS.md)" "STALE MARKER TEXT"
assert_has "and leaves the markers in place for the next one" "$(cat AGENTS.md)" "harness:begin"
assert_has "saying so, because it is the one project file it may rewrite" "$OUT" "AGENTS.md"
assert_has "and its next steps verify the upgrade with --full" "$OUT" "scripts/harness/verify --full"
assert_no "never with --docs-only, which refuses a change to the gate" "$OUT" "verify --docs-only"
printf '# Only mine\n' > AGENTS.md
"$NORMA" upgrade >/dev/null 2>&1
assert_eq "and once the markers are gone it never comes back" "$(cat AGENTS.md)" "# Only mine"
done_repo

# What lies outside the markers is the project's, and this is the test that says
# so: architecture notes, where-to-read-what, release process, house conventions.
new_repo
echo '{}' > package.json
"$NORMA" install --profile node >/dev/null
printf '# Mine\n\n## Architecture\nLayers: domain, data, presentation.\n\n%s\n## Harness\nSTALE\n%s\n\n## Release\nfastlane, see ops/release.md\n' \
  '<!-- harness:begin -->' '<!-- harness:end -->' > AGENTS.md
"$NORMA" upgrade >/dev/null 2>&1
A=$(cat AGENTS.md)
assert_has "what precedes the markers survives an upgrade" "$A" "Layers: domain, data, presentation."
assert_has "and what follows them too" "$A" "fastlane, see ops/release.md"
assert_no "only the block between them is replaced" "$A" "STALE"
assert_has "with the current block in its place" "$A" "auto-run-task"
done_repo

# The awk copies up to the begin marker and resumes at the end marker. Unpaired,
# it never resumes and deletes the rest of the file - which is why an unpaired
# marker is refused outright instead of processed hopefully. One trailing space
# on the end marker was enough to lose everything below it.
for broken in "begin-with-no-end" "end-that-does-not-match-to-the-byte"; do
  new_repo
  echo '{}' > package.json
  "$NORMA" install --profile node >/dev/null
  if [ "$broken" = "begin-with-no-end" ]; then
    printf '# Mine\n%s\nold\n\n## Release\nfastlane\n' '<!-- harness:begin -->' > AGENTS.md
  else
    printf '# Mine\n%s\nold\n%s \n\n## Release\nfastlane\n' '<!-- harness:begin -->' '<!-- harness:end -->' > AGENTS.md
  fi
  before=$(cat AGENTS.md)
  OUT=$("$NORMA" upgrade 2>&1)
  assert_has "refuses AGENTS.md with a $broken" "$OUT" "not a matching pair"
  assert_eq "and leaves the file byte for byte" "$(cat AGENTS.md)" "$before"
  assert_has "saying how to fix it" "$OUT" "exact to the byte"
  done_repo
done

# norma installs its own harness, and that is the one repository where a vendored
# copy is wrong: skills/ there IS the source, so a copy under .agents/ is a second
# version of it. Before this, an upgrade run in norma's own tree silently turned
# all eleven links into copies - undoing a decision docs/01-architecture.md calls
# load-bearing, and doing it where no consumer would ever notice.
NH=$(mktemp -d)
cp -R "$HOME_DIR/bin" "$HOME_DIR/core" "$HOME_DIR/skills" "$HOME_DIR/profiles" \
      "$HOME_DIR/templates" "$HOME_DIR/VERSION" "$NH/"
(cd "$NH" && git init -q && git config user.email t@example.com && git config user.name Test \
   && echo '{}' > package.json && "$NH/bin/norma" install --profile node) >/dev/null 2>&1
assert_eq "in norma's own repository a skill is a link into skills/, not a copy" \
  "$(readlink "$NH/.agents/skills/run-task")" "../../skills/run-task"
assert_eq "and Claude Code still reaches it the same way as anywhere else" \
  "$(readlink "$NH/.claude/skills/run-task")" "../../.agents/skills/run-task"

# The reason to run upgrade there at all: a skill added upstream needs its links.
rm -f "$NH/.agents/skills/commit" "$NH/.claude/skills/commit"
(cd "$NH" && "$NH/bin/norma" upgrade) >/dev/null 2>&1
assert_eq "upgrade creates the links a newly added skill needs" \
  "$(readlink "$NH/.agents/skills/commit")" "../../skills/commit"

ln -sfn ../../skills/renamed-upstream "$NH/.agents/skills/commit"
(cd "$NH" && "$NH/bin/norma" upgrade) >/dev/null 2>&1
assert_eq "and repairs one left pointing at a skill that moved" \
  "$(readlink "$NH/.agents/skills/commit")" "../../skills/commit"

rm -f "$NH/.agents/skills/commit"
mkdir -p "$NH/.agents/skills/commit" && echo copy > "$NH/.agents/skills/commit/SKILL.md"
OUT=$(cd "$NH" && "$NH/bin/norma" upgrade 2>&1)
assert_has "but a real directory there is reported, not silently replaced" "$OUT" "second copy of skills/commit"
assert_eq "and left where it is" "$(cat "$NH/.agents/skills/commit/SKILL.md")" "copy"
rm -rf "$NH"

# Paths alone would miss the tree this harness tells everyone to make: a worktree
# or second checkout of norma, driven by the INSTALLED cli. The paths differ, the
# repository is still norma, and copying would destroy its links just the same.
NW=$(mktemp -d)
cp -R "$HOME_DIR/bin" "$HOME_DIR/core" "$HOME_DIR/skills" "$HOME_DIR/profiles" \
      "$HOME_DIR/templates" "$HOME_DIR/VERSION" "$NW/"
(cd "$NW" && git init -q && git config user.email t@example.com && git config user.name Test \
   && echo '{}' > package.json && "$NORMA" install --profile node) >/dev/null 2>&1
assert_eq "another checkout of norma is still norma, whichever cli drives it" \
  "$(readlink "$NW/.agents/skills/run-task")" "../../skills/run-task"
rm -rf "$NW"

# A dry run that prints half the plan is worse than none: the link is how an
# agent reaches the skill, and it was never announced.
new_repo
echo '{}' > package.json
"$NORMA" install --profile node >/dev/null
rm -rf .agents/skills/commit .claude/skills/commit
OUT=$("$NORMA" upgrade --dry-run 2>&1)
assert_has "a dry run announces the skill it would vendor" "$OUT" "would vendor .agents/skills/commit"
assert_has "and the link an agent would reach it through" "$OUT" "would link .claude/skills/commit"
assert_nofile "and writes neither of them" .agents/skills/commit
done_repo

# Repairing, not just creating: a link pointing at the wrong place is exactly
# what survives a rename upstream, and doctor can only report it.
new_repo
echo '{}' > package.json
"$NORMA" install --profile node >/dev/null
ln -sfn ../../.agents/skills/somewhere-else .claude/skills/commit
"$NORMA" upgrade >/dev/null 2>&1
assert_eq "upgrade repairs a link pointing at the wrong skill" \
  "$(readlink .claude/skills/commit)" "../../.agents/skills/commit"
rm -f .claude/skills/commit
mkdir -p .claude/skills/commit && echo mine > .claude/skills/commit/SKILL.md
"$NORMA" upgrade >/dev/null 2>&1
assert_eq "but a real directory there is not the harness's to delete" \
  "$(cat .claude/skills/commit/SKILL.md)" "mine"
done_repo

fi # want upgrade
if want doctor; then
echo ""
echo "norma doctor"

new_repo
set +e
OUT=$("$NORMA" doctor 2>&1); RC=$?
set -e
assert_eq "fails on a repository without a harness" "$RC" 1
assert_has "and says what is missing" "$OUT" "norma install"
done_repo

new_repo
echo '{}' > package.json
"$NORMA" install --profile node >/dev/null
set +e
OUT=$("$NORMA" doctor 2>&1); RC=$?
set -e
assert_eq "passes on a fresh install" "$RC" 0
assert_has "warning about the templates it cannot fill" "$OUT" "TODO(harness)"
assert_has "and that land takes any green checks as green" "$OUT" "land waits for CI and takes any green checks as green"
assert_no "a fresh install sets HARNESS_FULL_PATHS from its profile" "$OUT" "no HARNESS_FULL_PATHS"
# A config.sh written before 0.31.1 has the profile's list commented out. upgrade
# leaves it byte for byte - the file is the project's - and doctor says what to add.
sed 's/^HARNESS_FULL_PATHS=/# HARNESS_FULL_PATHS=/' scripts/harness/config.sh > "$R/c" && cat "$R/c" > scripts/harness/config.sh
cp scripts/harness/config.sh "$R/c.old"
"$NORMA" upgrade --force >/dev/null 2>&1
if cmp -s scripts/harness/config.sh "$R/c.old"; then ok "upgrade keeps a config.sh with no HARNESS_FULL_PATHS as it was"; else no "upgrade keeps a config.sh with no HARNESS_FULL_PATHS as it was" "$(diff "$R/c.old" scripts/harness/config.sh)"; fi
OUT=$("$NORMA" doctor 2>&1) || true
assert_has "doctor warns when HARNESS_FULL_PATHS is not set" "$OUT" "no HARNESS_FULL_PATHS - a change to a dependency manifest, a lockfile or a toolchain pin outside the code paths runs no tests"
assert_has "suggesting the detected profile's list" "$OUT" "the node profile starts from HARNESS_FULL_PATHS=\"$(sed -n 's/^HARNESS_FULL_PATHS="\(.*\)"$/\1/p' "$HOME_DIR/profiles/node.sh")\""
# A5 (0.31.2): a bracket in a path pattern is named, with the list, as a problem.
assert_no "A5: doctor names no bracket where there is none" "$OUT" "are not supported in path patterns"
cp scripts/harness/config.sh "$R/c.a5"
printf '%s\n' 'HARNESS_LAND_OWNER_PATHS="db/** app/[slug]/page.tsx"' "HARNESS_REUSE_INERT_PATHS='reports/[a-z]*'" >> scripts/harness/config.sh
set +e; OUT=$("$NORMA" doctor 2>&1); RC=$?; set -e
assert_eq "A5: doctor fails on a bracket in a path pattern" "$RC" 1
assert_has "A5: naming the list and the pattern" "$OUT" "HARNESS_LAND_OWNER_PATHS holds app/[slug]/page.tsx - [ and ] are not supported in path patterns"
assert_has "A5: in single quotes too" "$OUT" "HARNESS_REUSE_INERT_PATHS holds reports/[a-z]*"
assert_has "A5: with the way out of a list that asks for more" "$OUT" "HARNESS_LAND_OWNER_PATHS holds app/[slug]/page.tsx - [ and ] are not supported in path patterns, so it cannot be read and what the list governs fails closed; write the bracket as ? (app/?slug?/page.tsx)"
assert_has "A5: and of one that lets a path through with less, where a ? would let more through" "$OUT" "HARNESS_REUSE_INERT_PATHS holds reports/[a-z]* - [ and ] are not supported in path patterns, so it cannot be read and what the list governs fails closed; write out each name it stands for"
assert_no "A5: and not the other patterns" "$OUT" "holds db/**"
cp "$R/c.a5" scripts/harness/config.sh
# Each assignment as config.sh may write it: a comment after the value is no
# pattern; a value over several lines, indented or after export is read whole.
cat >> scripts/harness/config.sh <<'A5EOF'
HARNESS_LAND_NO_CI="docs/** *.md" # CI skips these [see ci.yml]
HARNESS_FULL_PATHS="package.json
  app/[slug]/page.tsx"
  HARNESS_SELECT_PATHS="src/[x]/**"
export HARNESS_REVIEW_DEEP_PATHS='db/[y]/**'
# HARNESS_DOCS_ONLY_PATHS="x/[a]"
A5EOF
set +e; OUT=$("$NORMA" doctor 2>&1); RC=$?; set -e
assert_no "A5: a comment after the value is no pattern" "$OUT" "see ci.yml"
assert_has "A5: a value over several lines is read whole" "$OUT" "HARNESS_FULL_PATHS holds app/[slug]/page.tsx"
assert_has "A5: an indented assignment is read" "$OUT" "HARNESS_SELECT_PATHS holds src/[x]/**"
assert_has "A5: so is one after export" "$OUT" "HARNESS_REVIEW_DEEP_PATHS holds db/[y]/**"
assert_no "A5: and a commented-out one is not" "$OUT" "x/[a]"
cp "$R/c.a5" scripts/harness/config.sh
echo 'HARNESS_FULL_PATHS=""' >> scripts/harness/config.sh
OUT=$("$NORMA" doctor 2>&1) || true
assert_has "an empty HARNESS_FULL_PATHS warns too" "$OUT" "no HARNESS_FULL_PATHS"
cp "$R/c.old" scripts/harness/config.sh
echo "HARNESS_FULL_PATHS='package-lock.json'" >> scripts/harness/config.sh
OUT=$("$NORMA" doctor 2>&1) || true
assert_has "and so does a single-quoted one, which the hook does not read" "$OUT" "no HARNESS_FULL_PATHS"
cp "$R/c.old" scripts/harness/config.sh
echo 'HARNESS_LAND_REQUIRED_CHECKS="ci"' >> scripts/harness/config.sh
OUT=$("$NORMA" doctor 2>&1) || true
assert_no "not once the required checks are named" "$OUT" "takes any green checks as green"
sed '$d' scripts/harness/config.sh > "$R/c" && cat "$R/c" > scripts/harness/config.sh
echo 'HARNESS_LAND_VERIFY="local"' >> scripts/harness/config.sh
OUT=$("$NORMA" doctor 2>&1) || true
assert_no "nor when land is on local evidence" "$OUT" "takes any green checks as green"
assert_has "but on local evidence with no docs list it says documentation needs the full suite" "$OUT" "land on local evidence lands no change without tests, documentation included - declare the paths no test reads in HARNESS_DOCS_ONLY_PATHS"
assert_has "for a pull request with no code, and one with code beside anything else, with an example no test reads" "$OUT" "HARNESS_DOCS_ONLY_PATHS (docs/**, say), or every pull request with no code needs the full suite, and with the built-in map so does one with code beside anything else"
echo 'HARNESS_DOCS_ONLY_PATHS=""' >> scripts/harness/config.sh
OUT=$("$NORMA" doctor 2>&1) || true
assert_has "an empty docs list declares nothing" "$OUT" "land on local evidence lands no change without tests"
sed '$d' scripts/harness/config.sh > "$R/c" && cat "$R/c" > scripts/harness/config.sh
echo 'HARNESS_DOCS_ONLY_PATHS="docs/**"' >> scripts/harness/config.sh
OUT=$("$NORMA" doctor 2>&1) || true
assert_no "not once the list is declared" "$OUT" "HARNESS_DOCS_ONLY_PATHS (docs/**"
sed '$d' scripts/harness/config.sh > "$R/c" && cat "$R/c" > scripts/harness/config.sh
sed '$d' scripts/harness/config.sh > "$R/c" && cat "$R/c" > scripts/harness/config.sh
assert_has "and checking the land script is there" "$OUT" "ok  scripts/harness/land present and executable"
rm scripts/harness/land
set +e
OUT=$("$NORMA" doctor 2>&1); RC=$?
set -e
assert_eq "fails when the land script is missing" "$RC" 1
assert_has "and says how to bring it back" "$OUT" "scripts/harness/land present and executable - run 'norma upgrade'"
done_repo

# The hook check is the gate's, and doctor asks it rather than keeping its own.
# The merge hook is a warning, not a blocking problem: the covered route
# (`--no-commit`, verify, `commit`) still works, and a project that keeps its own
# hook is not wrong - but a conflict-free merge would then skip the gate.
new_repo
echo '{}' > package.json
"$NORMA" install --profile node >/dev/null
rm .githooks/pre-merge-commit
set +e
OUT=$("$NORMA" doctor 2>&1); RC=$?
set -e
assert_has "doctor warns when the merge hook is missing" "$OUT" "pre-merge-commit is missing"
assert_eq "as a warning, not a blocking problem" "$RC" 0
done_repo

new_repo
echo '{}' > package.json
"$NORMA" install --profile node >/dev/null
set +e
OUT=$("$NORMA" doctor 2>&1); RC=$?
set -e
assert_has "doctor reports the hook the gate finds armed" "$OUT" "ok  core.hooksPath points at .githooks and git runs .githooks/pre-commit"
git config core.hooksPath "$HOME/elsewhere/.githooks"
set +e
OUT=$("$NORMA" doctor 2>&1); RC=$?
set -e
assert_eq "and fails on the gate's finding" "$RC" 1
assert_has "in the gate's words" "$OUT" "core.hooksPath is an absolute path"
# A verify from before --check-hook would read the flag as a test target: doctor
# does not run it, and checks the old way until the next upgrade.
printf '#!/bin/sh\ntouch "%s/old-verify-ran"\n' "$R" > scripts/harness/verify
git config core.hooksPath .githooks
set +e
OUT=$("$NORMA" doctor 2>&1); RC=$?
set -e
assert_nofile "doctor never runs a verify that does not know --check-hook" "$R/old-verify-ran"
assert_has "and checks the hook itself instead" "$OUT" "ok  core.hooksPath points at .githooks"
done_repo

new_repo
echo '{}' > package.json
"$NORMA" install --profile node >/dev/null
set +e
OUT=$("$NORMA" doctor 2>&1); RC=$?
set -e
assert_has "doctor warns while REVIEW.md is still a template" "$OUT" "REVIEW.md still has TODO(harness)"
assert_eq "as a warning, not a blocking problem" "$RC" 0
printf '# Our review\n\nMoney is never a float.\n' > REVIEW.md
OUT=$("$NORMA" doctor 2>&1)
assert_has "and passes it once the decisions are written" "$OUT" "ok  REVIEW.md"
assert_no "with no warning left about it" "$OUT" "REVIEW.md still has"
rm REVIEW.md
set +e
OUT=$("$NORMA" doctor 2>&1); RC=$?
set -e
assert_has "a project without one is told where it comes from" "$OUT" "no REVIEW.md"
assert_eq "without failing, because the file is optional" "$RC" 0
printf 'ours\n' > review.md
OUT=$("$NORMA" doctor 2>&1)
assert_has "doctor warns about REVIEW.md in another case" "$OUT" "review.md is not REVIEW.md"
assert_no "and does not call it missing" "$OUT" "no REVIEW.md"
rm review.md
mkdir REVIEW.md
OUT=$("$NORMA" doctor 2>&1)
assert_has "doctor warns about a REVIEW.md that is not a regular file" "$OUT" "REVIEW.md is not a regular file"
rmdir REVIEW.md
printf '# Ours\n' > "$R.elsewhere"
ln -s "$R.elsewhere" REVIEW.md
OUT=$("$NORMA" doctor 2>&1)
assert_has "a symlink included" "$OUT" "REVIEW.md is not a regular file"
rm -f REVIEW.md "$R.elsewhere"
done_repo

new_repo
echo '{}' > package.json
"$NORMA" install --profile node >/dev/null
ln -sfn "$HOME/somewhere/skill" .claude/skills/escaping
set +e
OUT=$("$NORMA" doctor 2>&1); RC=$?
set -e
assert_eq "catches a symlink that escapes the repository" "$RC" 1
assert_has "explaining why it matters" "$OUT" "another machine"
done_repo

# The gate deliberately does not refuse for this - verification must not gain a
# way to fail that has nothing to do with the code - so doctor is the only place
# a human is told that the next task is about to collect evidence against
# somebody else's identity.
new_repo
echo '{}' > package.json
"$NORMA" install --profile node >/dev/null
git switch -qc branch-a
sh scripts/harness/run start task-a >/dev/null
git switch -qc branch-b
set +e
OUT=$("$NORMA" doctor 2>&1); RC=$?
set -e
assert_has "doctor reports a run left open on another branch" "$OUT" "branch-a"
assert_has "and how to end it" "$OUT" "run close"
assert_eq "as a warning, not a blocking problem" "$RC" 0
done_repo

fi # want doctor
if want installsh; then
# ------------------------------------------------------- the install script ----
echo ""
echo "install.sh"

# A release repository whose newest version is not the newest as text - 0.10.0
# sorts before 0.2.0 that way - plus a tag that is not a version at all.
new_repo
SRC=$R
mkdir bin
# Resolves its own link, as the real one does, to find VERSION.
printf '#!/bin/sh\nme=$(readlink "$0" || echo "$0")\necho "norma $(cat "$(dirname "$me")/../VERSION")"\n' > bin/norma
chmod +x bin/norma
for v in 0.2.0 0.10.0 0.9.0 nightly; do
  echo "$v" > VERSION
  git add -A && git commit -qm "$v" && git tag "$v"
done
cd "$HOME_DIR"

# Runs install.sh against $SRC into the throwaway directory $I, with any extra
# environment given as arguments.
inst() {
  set +e
  OUT=$(env NORMA_REPO="$SRC" NORMA_HOME="$I/norma" NORMA_BIN_DIR="$I/bin" "$@" \
    sh "$HOME_DIR/install.sh" 2>&1)
  RC=$?
  set -e
}

I=$(mktemp -d)
inst
assert_eq "installs" "$RC" 0
assert_eq "the latest release by version, not by string order" "$("$I/bin/norma")" "norma 0.10.0"
assert_has "and says where it went" "$OUT" "$I/norma"
assert_has "and that the link directory is not on PATH" "$OUT" "Add $I/bin to your PATH"
inst NORMA_VERSION=0.2.0
assert_eq "running it again moves the install to a pinned release" "$("$I/bin/norma")" "norma 0.2.0"
rm -rf "$I"

# A link to another checkout is somebody's working copy - the maintainer's
# development clone, for one - and repointing it would change what they run.
I=$(mktemp -d)
mkdir "$I/bin"
ln -s /elsewhere/bin/norma "$I/bin/norma"
inst
assert_eq "refuses a norma link that points elsewhere" "$RC" 1
assert_has "naming where it points" "$OUT" "/elsewhere/bin/norma"
assert_nofile "before cloning anything" "$I/norma"
assert_eq "and leaves the link alone" "$(readlink "$I/bin/norma")" "/elsewhere/bin/norma"
rm -rf "$I"

I=$(mktemp -d)
mkdir "$I/norma"
touch "$I/norma/somebodys-file"
inst
assert_eq "refuses a NORMA_HOME that is not a norma checkout" "$RC" 1
assert_has "and says how to get past it" "$OUT" "set NORMA_HOME"
assert_nofile "without linking anything" "$I/bin/norma"
rm -rf "$I"

I=$(mktemp -d)
mkdir "$I/bin"
echo "somebody's script" > "$I/bin/norma"
inst
assert_eq "refuses a file where the link would go" "$RC" 1
assert_eq "and leaves it as it was" "$(cat "$I/bin/norma")" "somebody's script"
rm -rf "$I"

# Without a release there is nothing to pin, and installing master is what the
# script exists to avoid. The non-version tag must not count as one.
cd "$SRC"
git tag -d 0.2.0 0.10.0 0.9.0 >/dev/null
cd "$HOME_DIR"
I=$(mktemp -d)
inst
assert_eq "refuses a repository with no release" "$RC" 1
assert_has "saying so" "$OUT" "found no release"
assert_nofile "without cloning" "$I/norma"
rm -rf "$I"

cd "$SRC"
done_repo
fi # want installsh

if want partition; then
echo ""
echo "the group partition"

# A static check of the partition itself: it reads the suite, it never re-runs
# it. Every group `--list` prints has one guard, the guards name nothing else,
# and no assertion call sits outside a guard.
SUITE=$HOME_DIR/test/run.sh
LIST=$(sh "$SUITE" --list)

missing=""
for g in $LIST; do
  grep -q "^if want $g; then$" "$SUITE" || missing="$missing $g"
done
assert_eq "every group --list prints has a guard in the suite" "$missing" ""

guarded=$(sed -n 's/^if want \([a-z][a-z]*\); then$/\1/p' "$SUITE" | sort -u)
listed=$(printf '%s\n' $LIST | sort -u)
assert_eq "the guards name exactly the groups --list prints" "$guarded" "$listed"

balanced=$(awk '
  /^if want [a-z][a-z]*( \|\| want [a-z][a-z]*)*; then$/ {
    name = $0; sub(/^if want /, "", name); sub(/; then$/, "", name)
    gsub(/ \|\| want /, " ", name)
    stack[++depth] = name; next
  }
  /^fi # want [a-z][a-z]*( [a-z][a-z]*)*$/ {
    name = $0; sub(/^fi # want /, "", name)
    if (depth == 0) print NR ": closes " name " with nothing open"
    else if (stack[depth] != name) print NR ": closes " stack[depth] " as " name
    depth--; next
  }
  END { if (depth != 0) print "end: " depth " guards left open" }
' "$SUITE")
assert_eq "every guard opens and closes once, under its own name" "$balanced" ""

# Assertions can follow `;`, `&&`, `||`, `(` and `)` (a case arm), or come after
# `then`/`else`/`do`. The scan starts at the first guard, so the preamble's own
# `ok`/`no` definitions are not counted. A guard naming several groups - one
# block shared by them - counts as one, opened and closed by the same names.
outside=$(awk '
  /^if want [a-z][a-z]*( \|\| want [a-z][a-z]*)*; then$/ { depth++; started = 1; next }
  /^fi # want [a-z][a-z]*( [a-z][a-z]*)*$/               { depth--; next }
  {
    if (!started || depth != 0) next
    if ($0 ~ /^[[:space:]]*(assert_[a-z_]*|ok|no)[[:space:]]/ ||
        $0 ~ /(&&|\|\||[;&|()])[[:space:]]*(assert_[a-z_]*|ok|no)[[:space:]]/ ||
        $0 ~ /(then|else|do)[[:space:]]+(assert_[a-z_]*|ok|no)[[:space:]]/)
      print NR ": " $0
  }
' "$SUITE")
assert_eq "no assertion sits outside a group" "$outside" ""

# A part the runner does not start would not run, and nothing would say so; one
# started twice, or an assertion of a parted group outside every part, would be
# counted more than once. So the parts are read back from the guards, and have to be what
# parts_of answers, once each.
parts_guarded=$(awk '
  /^if want [a-z][a-z]*; then$/ { g = $3; sub(/;$/, "", g) }
  /^if groups_selected [a-z ]*; then$/ { g = $0; sub(/^if groups_selected /, "", g); sub(/; then$/, "", g) }
  /^fi$/ || /^fi # want / { g = "" }
  g != "" && match($0, /(^|[^a-z_])part [a-z0-9][a-z0-9]*; then/) {
    x = substr($0, RSTART, RLENGTH - 6); sub(/^.*part /, "", x)
    n = split(g, gs, " "); for (i = 1; i <= n; i++) print gs[i] "/" x
  }' "$SUITE" | sort -u)
command -v dash >/dev/null 2>&1 || parts_guarded=$(printf '%s\n' "$parts_guarded" | grep -v '/dash$')
parts_run=$(for g in $LIST; do for p in $(parts_of "$g"); do echo "$g/$p"; done; done | sort)
assert_eq "every part a group guards is started, once, and no other" "$parts_run" "$parts_guarded"

unparted=$(awk '
  NR == FNR { split($0, p, "/"); parted[p[1]] = (p[2] ~ /^[0-9]/ ? "sections" : "shells"); next }
  /^[a-z_][a-z0-9_]*\(\) \{$/ { fn++ }
  /^}\047?$/ && fn { fn-- } # or the end of a quoted config.sh that defines one
  /^if want [a-z][a-z]*; then$/ { g = $3; sub(/;$/, "", g); open = ""; next }
  /^fi # want / { if (open != "") print FNR ": part " open " left open"; g = ""; open = ""; next }
  !(g in parted) || /^[[:space:]]*#/ { next }
  /^if part [a-z0-9]*; then( #.*)?$/ { if (open != "") print FNR ": inside part " open; open = $3; sub(/;$/, "", open); next }
  /^fi # part [a-z0-9]*$/ { if ($4 != open) print FNR ": closes part " open " as " $4; open = ""; next }
  open == "" && !(fn && parted[g] == "shells") && ($0 ~ /^[[:space:]]*(assert_[a-z_]*|ok|no)[[:space:]]/ ||
    $0 ~ /(&&|\|\||[;&|()])[[:space:]]*(assert_[a-z_]*|ok|no)[[:space:]]/ ||
    $0 ~ /(then|else|do)[[:space:]]+(assert_[a-z_]*|ok|no)[[:space:]]/) { print FNR ": " $0 }
  END { if (fn) print "the functions do not balance: " fn }
' - "$SUITE" <<PARTS
$parts_guarded
PARTS
)
assert_eq "and no assertion of a group with parts sits outside them" "$unparted" ""
# norma's own impact map selects only groups --list prints, and the adapter runs
# what it selects - or the whole suite for anything named that is not a group.
map_unknown=$(awk '$1 == "uc" { for (i = 3; i <= NF && $i !~ /^#/; i++) print $i }' "$HOME_DIR/impact.map" \
  | awk -v list="$(printf '%s ' $LIST)" 'BEGIN { n = split(list, g, " "); for (i = 1; i <= n; i++) ok[g[i]] = 1 } !($0 in ok)')
assert_eq "every target in impact.map is a group --list prints" "$map_unknown" ""
ADAPTER=$(cd "$HOME_DIR" && sh -c '. scripts/harness/config.sh; run() { echo "RUN $*"; }
  harness_test_selected land trusted; harness_test_selected land "what I verified"; harness_test_selected' 2>&1)
assert_eq "the adapter runs the groups selected, and the suite otherwise" "$ADAPTER" "RUN ./test/run.sh --parallel land trusted
harness: 'what I verified' is not a test group - the whole suite runs
RUN ./test/run.sh --parallel
RUN ./test/run.sh --parallel"


# A prefix assignment to a command leaks: under macOS sh (bash 3.2 in sh mode) the
# variable outlives the call, so the groups after it run their gate under a shell
# nobody chose for them. The shell is set as a plain assignment, and unset, instead.
coupled=$(grep -n 'VSH=[a-z]* [a-z_]*suite' "$SUITE" || true)
assert_eq "no group picks its shell with a prefix assignment" "$coupled" ""

# And the shell a group sets for its dash pass must be dropped on the very next
# line, or the groups after it inherit it just the same.
dropped=$(awk '
  { line[NR] = $0 }
  END {
    for (i = 1; i <= NR; i++)
      if (line[i] ~ /if command -v dash .*VSH=dash; [a-z_]*suite; fi/ &&
          line[i + 1] !~ /^[[:space:]]*unset VSH$/)
        print "line " i ": no unset VSH after it"
  }
' "$SUITE")
assert_eq "every dash pass drops VSH on the next line" "$dropped" ""

# The parallel runner: `--jobs N` re-execs each group as its own child
# (test/parallel.sh) and prints the report a serial run prints. The tests drive
# it with a tiny fixture suite rather than the real one - same contract, a
# second instead of minutes - so they can force the failures the real suite
# never has.
PQ=$(mktemp -d)
mkdir -p "$PQ/tmp"
cat > "$PQ/suite.sh" <<'FIXTURE'
#!/bin/sh
# A stand-in for test/run.sh: --list, one group per argument, the same report.
case $1 in
  --list) printf '%s\n' alpha beta gamma delta; exit 0 ;;
esac
pass=0
fail=0
ok() { pass=$((pass + 1)); printf '  ok    %s\n' "$1"; }
no() { fail=$((fail + 1)); printf '  FAIL  %s\n        %s\n' "$1" "$2"; }
echo ""
echo "the $1 group"
case $1 in
  alpha) ok "alpha one"; ok "alpha two" ;;
  beta) ok "beta one"; no "beta two" "it fails on purpose" ;;
  gamma) exit 3 ;;
  delta) kill -9 $$ ;;
esac
echo ""
printf '%s passed, %s failed\n' "$pass" "$fail"
[ "$fail" -eq 0 ]
FIXTURE
PAR=$HOME_DIR/test/parallel.sh

# run the parallel runner against the fixture: OUT is the report, PERR the line
# that says how many jobs it chose
par() {
  set +e
  OUT=$(TMPDIR="$PQ/tmp" sh "$PAR" "$@" 2>"$PQ/stderr")
  RC=$?
  set -e
  PERR=$(cat "$PQ/stderr")
}

par --jobs 2 "$PQ/suite.sh" alpha beta gamma
assert_eq "the parallel runner sums the groups' counts" \
  "$(printf '%s\n' "$OUT" | tail -1)" "3 passed, 2 failed"
assert_eq "and fails when a group failed" "$RC" 1
assert_eq "printing the groups in the order they were named" \
  "$(printf '%s\n' "$OUT" | grep '^the [a-z]* group$' | tr '\n' ' ')" \
  "the alpha group the beta group the gamma group "
assert_has "a child that ends without a summary is named" "$OUT" \
  "FAIL  gamma ended without a summary line (exit 3)"

# One job is the serial report, byte for byte: the same blank lines, the same
# per-group output and the same single summary line.
par --jobs 1 "$PQ/suite.sh" alpha beta
cat > "$PQ/expected" <<'EXPECTED'

the alpha group
  ok    alpha one
  ok    alpha two

the beta group
  ok    beta one
  FAIL  beta two
        it fails on purpose

3 passed, 1 failed
EXPECTED
assert_eq "one job prints the serial report" "$OUT" "$(cat "$PQ/expected")"

# --first moves when a group starts, never where the report shows it, and a name
# it does not know, or knows twice, starts nothing twice.
cat > "$PQ/order.sh" <<'ORDER'
#!/bin/sh
echo "$1" >> "$STARTED"
printf 'the %s\n\n1 passed, 0 failed\n' "$1"
ORDER
STARTED=$PQ/started; export STARTED
par --jobs 1 --first "gamma nope beta gamma" "$PQ/order.sh" alpha beta/1 beta/2 gamma
assert_eq "--first starts the named groups' parts first, each once" \
  "$(tr '\n' ' ' < "$STARTED")" "gamma beta/1 beta/2 alpha "
assert_eq "and the report keeps the order given" \
  "$(printf '%s\n' "$OUT" | grep '^the ' | tr '\n' ' ')" "the alpha the beta/1 the beta/2 the gamma "
unset STARTED

# The git of the suite: the one on PATH, and on a Mac the one /usr/bin/git stands
# in for, reached without asking xcrun on every call.
cat > "$PQ/git.sh" <<'WHICH'
#!/bin/sh
printf '%s %s\n' "$(command -v git)" "$(git --version)"
made=$(mktemp -d); git init -q "$made" 2>&1
printf 'made %s\n' "$(ls -A "$made/.git" "$made/.git/info" 2>&1 | grep -v : | tr '\n' ' ')"
printf 'own commands %s\n' "$(ls "$(git --exec-path)" | wc -l | tr -d ' ')"
rm -rf "$made"; printf '\n1 passed, 0 failed\n'
WHICH
mkdir -p "$PQ/gitbin"
printf '#!/bin/sh\necho "a git of my own"\n' > "$PQ/gitbin/git"; chmod +x "$PQ/gitbin/git"
PATH="$PQ/gitbin:$PATH" par --jobs 1 "$PQ/git.sh" alpha
PATH=${PATH#"$PQ/gitbin:"}
assert_has "a git ahead of the system's is the one the suite uses" "$OUT" "$PQ/gitbin/git a git of my own"
OUTER=$PATH; PATH=/usr/bin:/bin:/usr/sbin:/sbin
par --jobs 1 "$PQ/git.sh" alpha
SYS_GIT=$(sh "$PQ/git.sh"); PATH=$OUTER
SYS_GIT=${SYS_GIT#* }
assert_has "the system's git is the same git, templates and commands included" "$OUT" "${SYS_GIT%1 passed*}"
if [ "$(uname)" = Darwin ] && xcrun --find git >/dev/null 2>&1; then
  assert_no "and on a Mac is not the stand-in" "$OUT" "/usr/bin/git "
fi
assert_eq "leaving nothing behind" "$(ls -A "$PQ/tmp" | wc -l | tr -d ' ')" "0"

# A group killed outright: the report cannot pass by saying nothing.
par --jobs 3 "$PQ/suite.sh" delta
assert_eq "a killed group fails the run" "$RC" 1
assert_has "and is named with the status it died with" "$OUT" \
  "FAIL  delta ended without a summary line (exit 137)"

# The default is bounded: at least one, never more than the cap of six.
par "$PQ/suite.sh" alpha
JOBS_DEFAULT=$(printf '%s\n' "$PERR" \
  | sed -n 's/^norma test suite: \([0-9][0-9]*\) jobs\{0,1\} at a time.*/\1/p')
jobs_bounded=no
case $JOBS_DEFAULT in 1|2|3|4|5|6) jobs_bounded=yes ;; esac
assert_eq "the default job count is at least one and never above six" "$jobs_bounded" "yes"

# What it answers for a machine: three quarters of its cpus, six at most, less
# what is already running, and a number given by hand as it is.
cat > "$PQ/gitbin/getconf" <<'CPUS'
#!/bin/sh
echo "$FAKE_CPUS"
CPUS
# sysctl writes the load with the decimal comma of the user's locale.
printf '#!/bin/sh\n[ "$LC_ALL" = C ] || FAKE_LOAD=$(echo "$FAKE_LOAD" | tr . ,)\necho "{ $FAKE_LOAD 0 0 }"\n' > "$PQ/gitbin/sysctl"
printf '#!/bin/sh\ncase $* in *loadavg*) echo "$FAKE_LOAD" ;; *) exec %s "$@" ;; esac\n' "$(command -v cut)" > "$PQ/gitbin/cut"
rm "$PQ/gitbin/git"; chmod +x "$PQ/gitbin/"*
for machine in 1:0.0:1 2:0.0:1 4:0.0:3 8:1.9:6 8:4.2:4 8:9.5:1 16:2.0:6 16:12.0:4; do
  FAKE_CPUS=${machine%%:*}; FAKE_LOAD=${machine#*:}; FAKE_LOAD=${FAKE_LOAD%:*}; export FAKE_CPUS FAKE_LOAD
  set +e
  PERR=$(env -u NORMA_TEST_JOBS LC_ALL= PATH="$PQ/gitbin:$PATH" TMPDIR="$PQ/tmp" sh "$PAR" "$PQ/suite.sh" alpha 2>&1 >/dev/null)
  set -e
  assert_has "$FAKE_CPUS cpus under a load of $FAKE_LOAD run ${machine##*:} at a time" "$PERR" "suite: ${machine##*:} job"
done
set +e
PERR=$(PATH="$PQ/gitbin:$PATH" NORMA_TEST_JOBS=7 TMPDIR="$PQ/tmp" sh "$PAR" "$PQ/suite.sh" alpha 2>&1 >/dev/null)
set -e
unset FAKE_CPUS FAKE_LOAD
assert_has "and NORMA_TEST_JOBS is taken as given" "$PERR" "suite: 7 jobs"

# A part is run by its name, alone; anything else is refused before anything runs.
for bad_part in land/9 gate/1 selector/1 land/ "land/1 gate"; do
  set +e
  sh "$SUITE" $bad_part >/dev/null 2>&1
  RC=$?
  set -e
  assert_eq "$bad_part is refused" "$RC" 2
done

# And the flags that are not a count are refused before anything runs.
for bad_jobs in 0 -1 three; do
  set +e
  sh "$SUITE" --jobs "$bad_jobs" >/dev/null 2>&1
  RC=$?
  set -e
  assert_eq "--jobs $bad_jobs is refused" "$RC" 2
done
set +e
sh "$SUITE" --jobs >/dev/null 2>&1
RC=$?
set -e
assert_eq "--jobs with no value is refused" "$RC" 2

# Interrupted: no child left running and no temporary directory left behind.
cat > "$PQ/hang.sh" <<'HANG'
#!/bin/sh
echo ""
echo "the hang group"
sleep 60 &
printf '%s\n' "$!" > "$SENTINEL.tmp"
mv "$SENTINEL.tmp" "$SENTINEL"
wait
HANG
mkdir -p "$PQ/scratch"
TMPDIR=$PQ/scratch SENTINEL="$PQ/sleeper" sh "$PAR" "$PQ/hang.sh" hang >/dev/null 2>&1 &
IRUN=$!
wait_for "$PQ/sleeper"
# The pid is published by an atomic mv, so the sentinel never exists empty on
# disk; waiting for content as well keeps a loaded machine from handing the
# assertions below an empty file, which would make them check nothing.
wait_n=0
while [ ! -s "$PQ/sleeper" ] && [ "$wait_n" -lt 100 ]; do
  sleep 0.1
  wait_n=$((wait_n + 1))
done
# Each precondition is asserted, so the check below cannot pass by checking
# nothing: the sentinel exists, names a pid, and that sleeper is running.
assert_file "the interrupted group started its sleeper" "$PQ/sleeper"
SLEEPER=$(cat "$PQ/sleeper" 2>/dev/null || :)
case $SLEEPER in ''|*[!0-9]*) SLEEPER="" ;; esac
assert_eq "and it is alive before the interrupt" \
  "$([ -n "$SLEEPER" ] && kill -0 "$SLEEPER" 2>/dev/null && echo alive)" "alive"
kill -TERM "$IRUN"
# The sleeper must be gone within seconds of the TERM - not when its sleep runs
# out: a runner that only waited for its children would pass a check made after
# `wait`. It is checked first, and killed if it is still there, so the runner
# can finish either way.
gone=no
gn=0
while [ -n "$SLEEPER" ] && [ "$gn" -lt 50 ]; do
  gn=$((gn + 1))
  if ! kill -0 "$SLEEPER" 2>/dev/null; then gone=yes; break; fi
  sleep 0.1
done
# Killed by pid, as a serial run would be: in the unlikely window where the
# sleeper has just died and the pid was reused, this signals an unrelated
# process - the liveness check above is what the assertion rests on, not this.
if [ "$gone" = no ] && [ -n "$SLEEPER" ]; then kill -9 "$SLEEPER" 2>/dev/null || :; fi
set +e; wait "$IRUN"; IRC=$?; set -e
assert_eq "an interrupted runner fails" "$([ "$IRC" -ne 0 ] && echo failed)" "failed"
assert_eq "and leaves no child process behind" "$gone" "yes"
assert_eq "and no temporary directory" "$(ls -A "$PQ/scratch" | wc -l | tr -d ' ')" "0"

rm -rf "$PQ"
fi # want partition

# --------------------------------------------------------------------- end ----
echo ""
printf '%s passed, %s failed\n' "$pass" "$fail"
[ "$fail" -eq 0 ]
