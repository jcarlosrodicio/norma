# Stack adapter for scripts/harness/verify. This is the ONE file per project that
# the harness does not own: edit it freely, it is never overwritten by an upgrade.
#
# norma is written in POSIX sh and has no build, so no profile fits: this one is
# hand-written. `run` routes through rtk when installed and calls the command
# directly when not.

# Everything that ships or is tested. `docs/`, `README.md`, `AGENTS.md` and
# `VERSION` are outside, so a documentation commit can use --docs-only.
HARNESS_CODE_PATHS="bin core profiles skills templates test scripts install.sh"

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
# lasts, a change to bin/ or core/ wants a hand check under dash (dash -n, and the
# parts of the suite that run there). An interim step towards mode B
# (docs/proposals/0.30.0-evidence-based-integration.md), whose protections (#57,
# #59) are not built yet.
HARNESS_LAND_NO_CI="**"

# Review tiers (0.29.0): land sets the minimum review tier from the paths, and
# derives the round count from the norma/review statuses. The owner's call,
# 2026-12-04. core/ is the gate, hook and landing script every consumer runs, so
# a change there is reviewed Deep like this repository's own harness is.
HARNESS_REVIEW_TIERS=on
HARNESS_REVIEW_DEEP_PATHS="core/**"

SHELL_FILES="install.sh bin/norma core/verify core/run core/land core/pre-commit test/run.sh test/fixtures/config.sh scripts/harness/config.sh"

harness_gates() {
  echo "harness: static gates"
  for f in $SHELL_FILES profiles/*.sh; do
    sh -n "$f" || return 1
  done
  echo "harness: $(printf '%s\n' $SHELL_FILES profiles/*.sh | wc -l | tr -d ' ') shell files parse"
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
  # a group, and then the whole suite runs, as it did before the map: about nine
  # minutes on a Mac.
  hts_groups=" $(./test/run.sh --list | tr '\n' ' ') "
  for hts_target in "$@"; do
    case $hts_groups in
      *" $hts_target "*) ;;
      *)
        echo "harness: '$hts_target' is not a test group - the whole suite runs"
        run ./test/run.sh
        return ;;
    esac
  done
  if [ $# -eq 0 ]; then run ./test/run.sh; return; fi
  run ./test/run.sh "$@"
}

harness_test_all() { run ./test/run.sh; }
