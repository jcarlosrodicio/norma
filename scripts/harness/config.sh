# Stack adapter for scripts/harness/verify. This is the ONE file per project that
# the harness does not own: edit it freely, it is never overwritten by an upgrade.
#
# norma is written in POSIX sh and has no build, so no profile fits: this one is
# hand-written. `run` routes through rtk when installed and calls the command
# directly when not.

# Everything that ships or is tested. `docs/`, `README.md` and `AGENTS.md` are
# outside the code paths - which of them a commit may verify --docs-only is the
# list further down, HARNESS_DOCS_ONLY_PATHS. `VERSION` is inside: the
# CLI, land and the suite read it, and under land on local evidence a path that is
# neither code nor declared documentation runs the full suite anyway (0.31.2,
# Dec-1) - impact.map maps it FULL, so that reason is the map's own.
HARNESS_CODE_PATHS="bin core profiles skills templates test scripts install.sh VERSION"

# Under `Landing: agent` (docs/harness/mandatory-steps.md step 9) the agent lands
# the loop, the agents' files and the workflows too. The owner's call, 2026-10-30.
HARNESS_LAND_FIXED_PATHS=all

# Landing does not wait for GitHub CI: the owner switched it off on 2026-12-10, and
# the ruleset requires norma/review, bound to the head SHA, in place of the `gate`
# check under the strict up-to-date policy. What counts is the local gate, binding
# on every commit but a conflict-free merge commit and the merge land asks for when
# a pull request is behind (#57); client-side and self-attested (D9), nothing on the
# server checks the stamp. The dash run went with CI - it was `verify --full` on
# Ubuntu, where sh is dash, the strictest POSIX check the suite got - so while this
# lasts only the execution stays a hand check: `dash -n` is in the gate now, but
# nothing runs the parts of the suite that run under dash. An interim step towards
# mode B (docs/proposals/0.30.0-evidence-based-integration.md), whose protections
# (#57, #59) are not built yet. It took two things with it: master is no longer
# re-verified after a merge - CI ran on the push to master - and nothing runs on
# a clean runner any more, outside the local $HOME, tools and config.
HARNESS_LAND_NO_CI="**"

# Mode B (docs/02-flows.md): land merges on the stamp in the checkout at the head, which it checks itself.
HARNESS_LAND_VERIFY=local

# Under mode B a change lands with no tests only when every path is declared
# documentation here (0.31.1). Not README.md nor docs/03-skills.md: the suite
# reads both - see HARNESS_FULL_PATHS. Not AGENTS.md nor docs/harness/: policy
# files, which no list can declare.
HARNESS_DOCS_ONLY_PATHS="docs/01-architecture.md docs/02-flows.md docs/04-testing.md docs/proposals/**"

# Documents the suite reads (test/run.sh compares the review rounds they state
# with the skill's): a change to one can break a test, so it runs the suite.
HARNESS_FULL_PATHS="README.md docs/03-skills.md"

# With CI off the hook is the only gate that binds, so a change that weakens it is
# the owner's to land, whatever HARNESS_LAND_FIXED_PATHS hands over. The owner's
# call, 2026-12-10; interim until mode B.
HARNESS_LAND_OWNER_PATHS=".githooks/**"

# Review tiers (0.29.0): land sets the minimum review tier from the paths, and
# derives the round count from the norma/review statuses. The owner's call,
# 2026-12-04. core/ is the gate, hook and landing script every consumer runs, so
# a change there is reviewed Deep like this repository's own harness is.
HARNESS_REVIEW_TIERS=on
HARNESS_REVIEW_DEEP_PATHS="core/**"

SHELL_FILES="install.sh bin/norma core/verify core/run core/land core/pre-commit core/pre-merge-commit test/run.sh test/parallel.sh test/fixtures/config.sh scripts/harness/config.sh"

# The static gates: every shell file parses under sh, the vendored copies are this
# checkout's own, and the same files parse under dash too - the pass the remote CI
# job used to be the strictest source of, moved here and refused without dash.
harness_gates() {
  echo "harness: static gates"
  for f in $SHELL_FILES profiles/*.sh; do
    sh -n "$f" || return 1
  done
  echo "harness: $(printf '%s\n' $SHELL_FILES profiles/*.sh | wc -l | tr -d ' ') shell files parse"
  # A copy that differs runs code this checkout does not have, and with CI off
  # nothing else would notice. `norma upgrade --force` writes only what differs.
  drift=""
  for pair in core/verify:scripts/harness/verify core/run:scripts/harness/run \
    core/land:scripts/harness/land core/pre-commit:.githooks/pre-commit \
    VERSION:scripts/harness/VERSION; do
    cmp -s "${pair%%:*}" "${pair#*:}" || drift="$drift $pair"
  done
  if [ -n "$drift" ]; then
    echo "harness: these copies differ from this checkout:"
    for pair in $drift; do
      echo "  ${pair%%:*} - ${pair#*:}"
    done
    echo "harness: rewrite them, the differing files only, with: sh bin/norma upgrade --force (from the repository root)"
    return 1
  fi
  if command -v dash >/dev/null 2>&1; then
    for f in $SHELL_FILES profiles/*.sh; do
      dash -n "$f" || return 1
    done
    echo "harness: $(printf '%s\n' $SHELL_FILES profiles/*.sh | wc -l | tr -d ' ') shell files parse under dash"
  else
    echo "harness: dash is not on PATH, and the shell files must parse under it."
    echo "  install it - Debian/Ubuntu: apt install dash; macOS ships /bin/dash"
    return 1
  fi
  # shellcheck is deliberately NOT wired in: it is not installed here, and adding
  # a linter nobody has means the gate changes behaviour the day somebody does.
  # If you adopt it, pay its findings in the same change.
}

# Where the impact map is: the default branch's copy selects the test groups a
# change runs (`verify --changed`; `verify --explain` says what and why).
HARNESS_IMPACT_MAP="impact.map"

harness_test_selected() {
  # The targets are test/run.sh's groups (`test/run.sh --list`), as impact.map
  # selects them. Anything else named - what you were verifying, in words - is not
  # a group, and then the whole suite runs, as it did before the map.
  #
  # Either way the suite runs in parallel (`--parallel`: one child per group, at
  # most a job count read once from cpus and load at the start - not a lock, see
  # test/parallel.sh), so a full verification takes a few minutes instead of the
  # serial run's ten or more. `./test/run.sh` alone is still the serial suite.
  hts_groups=" $(./test/run.sh --list | tr '\n' ' ') "
  for hts_target in "$@"; do
    case $hts_groups in
      *" $hts_target "*) ;;
      *)
        echo "harness: '$hts_target' is not a test group - the whole suite runs"
        run ./test/run.sh --parallel
        return ;;
    esac
  done
  if [ $# -eq 0 ]; then run ./test/run.sh --parallel; return; fi
  run ./test/run.sh --parallel "$@"
}

harness_test_all() { run ./test/run.sh --parallel; }
