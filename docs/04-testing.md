# 04 · Testing

```sh
scripts/harness/verify --changed                   # the gate: parse + what impact.map requires
test/run.sh land                                   # one group, while iterating on land
test/run.sh land/2                                 # one part of a long group
test/run.sh                                        # the whole suite, serially
test/run.sh --list                                 # the group names, one per line
test/run.sh --parallel                             # every group, a few at a time
test/run.sh --jobs 2 gate stamp                    # two at a time, those groups
```

One suite, currently about 3500 tests: three and a half to four minutes with
`--parallel` on an 8-core Mac doing nothing else, and longer beside other
work. It is split into 22 section groups
plus `partition`, a static check of the split itself. Each test
belongs to exactly one group, and no assertion sits outside a guard. The gate parses
every shell file and then runs the groups the default branch's `impact.map` requires
for the change - `verify --explain` names them - which is the whole suite whenever
the change touches the gate, the hook, the harness's own files or a policy file.
With no argument every group runs in file order. Naming
groups runs only those, in file order whatever the order of the arguments; a
name must match exactly, `--list` takes no other argument, and an unknown,
malformed or empty one exits 2 with a message and runs nothing. The shared
helpers at the top always load, and so does the selector's fixture block, which
`trusted` and `reuse` read too.

**The groups also run in parallel.** `test/run.sh --parallel` - what
`scripts/harness/config.sh` runs, so the gate uses it too - hands the selected
groups to `test/parallel.sh`: one child, `sh test/run.sh <group>`, per group, each
with its own log, at most N at a time. Four groups are too long to be one child's
work, so they run as parts, `parts_of` in `test/run.sh`: `selector`, `trusted` and
`reuse` once per shell, `land` in four sections. A section ends where the behaviour
under test changes; every test makes its own repository, so a part needs no other,
and a helper two parts use is defined ahead of both. Those groups and `hook` start
first. Cutting `selector` and `reuse` by section as well was measured and gained
nothing: at six children the limit is the work itself, not its longest part. `partition` reads the parts back from the guards and
fails when one is not started, is started twice, or leaves an assertion outside.
The report holds the lines of the serial one, group by
group in `--list` order, closed by ONE summed summary line, so a group
that finishes early cannot reorder it. N is `--jobs`, then `NORMA_TEST_JOBS`, then
a default of `min(6, cpus*3/4)`, lowered to `cpus - floor(load1)` when that is
smaller, and never below one. It is computed **once, at the start**, from the cpu
count and the 1-minute load average - which itself lags what is running. It is
not a scheduler and not a lock: nothing is shared between runs, so several
verifications started at once each read the load at their own start, before the
others have raised it, and together they can still oversubscribe the machine.
`--jobs` or `NORMA_TEST_JOBS` is the way to hold a run down, or up, when you know
better. On a Mac the runner also asks `xcrun` once for the git that `/usr/bin/git`
stands in for, and gives the children that one: only when `/usr/bin/git` is the git
on `PATH`, only git, and only for the run.
A child that exits without printing a summary line cannot have passed - it is
named, counted as one failure and fails the run. With no flag the suite is
the serial one.

What an interrupted parallel run cleans up, checked on macOS under `sh` and
`dash` with a fixture group that runs nested shells and background `sleep`s:

| Signal | Sent to | Children and descendants | Logs |
| --- | --- | --- | --- |
| TERM, INT, HUP | the runner's pid | killed | removed |
| TERM, INT, HUP | the runner's whole process group (a tool's timeout or cancel, Ctrl-C, a closed terminal) | killed | removed |
| KILL | the runner's pid | **left running** to the end of their group | left under `$TMPDIR` |

The interrupted-parallel-run test in `test/run.sh` covers one row of that table:
TERM to the runner's pid. Every other row - INT and HUP, the whole process
group, and KILL - was checked by hand on macOS, under `sh` and `dash`.

On INT, TERM or HUP the runner walks its children's process tree (`ps`), sends
TERM to every process it finds, then KILL to the same list. Two limits it does
not try to cover: nothing can trap KILL, so a runner killed outright leaves its
groups running exactly as a killed serial suite would; and a process that is no
longer a descendant when the walk happens - one that ignores TERM and whose
parent shell a group-wide TERM already ended - is not found. The serial suite has
no trap of its own and cleans up nothing. And a runner started with `&` from a
non-interactive shell inherits INT as ignored, which POSIX does not let a script
trap, so INT does nothing to it there; TERM does.

`test/run.sh --list` prints, in file order: `gate`, `stamp`, `lifecycle`,
`contract`, `run`, `records`, `clock`, `floor`, `hook`, `selector`, `trusted`,
`reuse`, `hidden`, `hookcheck`, `land`, `install`, `profiles`, `start`, `skills`,
`upgrade`, `doctor`, `installsh`, `partition`.

It covers the gate's real
behaviour, the config contract, the hook's refusals - all but three: a git error
computing the tree, a non-full stamp during an undetermined merge, and a
`--is-ancestor` that cannot answer - the run context and what the gate records
through it, the floor guard, the land script against a fake `gh`, every stack profile and
the detection that chooses one, the shape of the skill library - including that
every pointer between skills and templates resolves and that each critical rule
is still in the file that owns it - `start`,
`install`, `upgrade` and `doctor`, and `install.sh` against a local release
repository.

It lives here, once, because the gate is the same file in every project. Before
this repository existed, the same eight tests were duplicated across three
projects in two languages - and the hook, the piece that actually enforces
anything, had no tests at all.

## How it works

Every test runs against a **throwaway git repository** created by `new_repo`,
with a stub stack adapter from `test/fixtures/config.sh` whose gates and runners
only echo. Nothing depends on a toolchain being installed, and nothing touches
this repository.

Helpers:

- `new_repo` creates the temporary repository **and moves into it**, setting `$R`.
- `done_repo` returns to the repository root and deletes it.
- `with_gate` copies `core/verify` plus the stub config into place.
- `with_run` copies `core/run` into place; a test that needs both calls both.
- `gate <args>` runs the gate, capturing combined output in `$OUT` and the exit
  code in `$RC`.
- `ctx <args>` does the same for `scripts/harness/run`.
- `assert_eq`, `assert_has`, `assert_no`, `assert_file`, `assert_nofile`.

## Conventions, each one paid for

- **Never call `new_repo` inside a command substitution.** `R=$(new_repo)` runs
  the `cd` in a subshell, so every later command lands in *this* repository
  instead of the temporary one. That mistake once wrote the harness into its own
  repo and left a branch named after a test.
- **A stale stamp is stale by content, not by age.** Since 0.29.0 the hook compares
  what is committed with the tree the stamp names, so a test makes a stamp stale
  by changing a file after `verify`, and `touch` alone must *not* make it stale -
  there is a test for that. Clock resolution still matters for the one place that
  reads mtimes, the 0.28.0 stamp kept for compatibility: a stamp and a staged file
  created in the same second are not ordered by `-nt`, so age it explicitly with
  `touch -t 202601011000 .harness/verified`.
- **Signals and files a test waits on live outside the repository**
  (`mktemp -d`), and its fakes under `.git/`: anything a test writes into the
  working tree while a verification runs changes the tree it is identifying, and
  the gate fails with `tree_changed` - which is what it is for.
- **A test that races a background run waits with a bound** (`wait_for`), so a
  regression fails the suite instead of hanging it.
- **Assert the exit code and the message.** The code proves the refusal; the text
  proves the human is told what to do next, which is half the value.
- **Assert what must *not* appear too**, with `assert_no` - that no placeholder
  survives in a refusal, that a stamp was not written by a refused run.
- **`--no-verify` in a test needs a comment** saying why. There is one, in the
  installer test: the hook it just installed correctly refuses that commit.
- **Assert that the gate survives a broken run context**, not only that it uses a
  working one. The whole claim of that feature is that recording evidence cannot
  cost a verification, and the only way that claim stays true is a test with a
  `scripts/harness/run` that exits non-zero.
- **An invariant that lives in prose can still be tested.** Which stage closes the
  run, and that it comes after the archive, is a line number comparison over two
  documents - the same trick the interview-round tests use. It costs four lines
  and it catches a reordering that would otherwise be found by a dead link in a
  merged pull request.
- **A rule moved to its owner is asserted in the owner.** The normative
  inventory lists each critical rule once, against the one file that owns it,
  with whitespace folded so rewrapping passes and rewording fails. A file that
  gave the rule away is asserted to keep a pointer to it, and the pointer check
  proves the target file - and the heading, when one is named - exists. A link's
  anchor must name a heading of its file, and a pointer by number - step 4, item
  4 - must still land on the title the test records for it, so renumbering fails
  instead of sending the agent elsewhere. Neither proves an agent follows the
  rule; only transcripts show that.

## Adding a test

Put it in the section that owns the behaviour - the gate, the config contract, the
hook, the stack profiles, the skill library, the installer - keep the name a
sentence about behaviour, and run the suite.
Every change to `core/` or `bin/` arrives with one; the count goes in the commit
message.
