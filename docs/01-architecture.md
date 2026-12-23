# 01 · Architecture

## What norma is

A tool that installs a **task harness** into any git repository and keeps it
up to date. The harness is everything around the model: the loop a task follows,
the verification gate that must pass before delivery, the architectural criteria,
and the skills that describe each stage.

The harness itself is agnostic to the agent by construction. Instructions are
referenced **by file path**, never by an agent's slash-command syntax, and the
enforcement rides on the two things every agent and every human passes through:
**git** and **an executable script**. Claude Code hooks, Codex config and Pi
packages are all things one agent reads and the others ignore, so none of them can
carry an obligation.

## Scope

**In scope.** The mechanical half of a harness: the gate, the git hook, the skill
library, prefab stack adapters, document templates, and the CLI that starts,
installs, upgrades and diagnoses them.

That CLI covers a project's whole life in one direction: `start` before there is a
repository, `install` once there is, `upgrade` as norma moves, `doctor` whenever
something feels off. The first of those writes no harness at all - it writes the
note that sends an agent to `start-project`, because a project that does not exist
yet needs a conversation before it needs a gate.

**Out of scope, deliberately.**

- **A boundary or dependency checker of its own.** Every stack already has one -
  dependency-cruiser, an import linter, an architecture test suite - and it is
  better than anything generic. The harness *calls* what the repository already
  has; `doctor` lists what it finds so nobody adds a second mechanism. This is not
  theory: a checker was once written here and deleted three commits later because
  the target repository already had a stronger one.
- **Computing a test selection.** The harness demands that a selection be named
  and recorded. Where a project defines a selector (`harness_select`), norma feeds
  it the change set, applies the guarantees around it - the changes that always
  run the full suite, the validation of its answer, named ∪ computed, a fallback to
  the full suite that is printed and recorded - and records the evidence. It
  computes no dependency graph and no stack-specific selection: which tests a
  change needs is the project's selector's call, or the agent's when it names them.
  *(0.30.0)* The one selector norma offers is declarative and optional: the
  project's own `impact.map`, which says which targets each path reaches.
- **Per-agent configuration.** MCP servers, skill visibility, model choice,
  per-agent hooks: all outside. They belong to the agent and to the project.
- **Anything that encodes a project decision.** See the ownership boundary below.

## The ownership boundary

This is the load-bearing decision. Get it wrong and either an upgrade destroys a
project's decisions, or the consumers drift apart until the harness means nothing.

| norma owns it - replaced on `upgrade` | The project owns it - never touched |
|---|---|
| `scripts/harness/verify` | `scripts/harness/config.sh` |
| `scripts/harness/run` | `.harness/` (runtime state, gitignored, nobody's to keep) |
| `scripts/harness/land` | `REVIEW.md` (the review's decisions; the method stays in `adversarial-review`) |
| `.githooks/pre-commit` | `docs/harness/mandatory-steps.md` |
| `.githooks/pre-merge-commit` (written only when absent) | an existing `.githooks/pre-merge-commit` |
| `.agents/skills/<vendored>` | `docs/harness/architecture-rules.md` |
| `scripts/harness/VERSION` | `openspec/config.yaml` |
| `AGENTS.md` between the harness markers | `AGENTS.md` outside them, or with no markers at all |

The rule behind the table: **norma owns what is identical everywhere; the project
owns everything that expresses a decision.** An installer cannot know your layers,
your phase conventions, or which shared architectural rules you adopt, and
pretending otherwise is how a harness turns into a framework that fights the
project.

Templates are therefore written **once**, arrive full of `TODO(harness)` markers,
and become the project's own from that moment. `doctor` keeps warning while the
markers are unfilled, and `skills/harness-setup` is the procedure that fills them
by interviewing the human.

## The pieces

### `core/verify` - the gate

Byte-identical in every project. Everything stack-specific lives in
`scripts/harness/config.sh`, which the gate **sources**. There is no generated
file, so there is nothing to regenerate and nothing that can drift out of sync
with the upstream copy.

The contract the config must satisfy, checked at startup - the gate refuses to run
if any part is missing:

```sh
HARNESS_CODE_PATHS="lib test main.go"                     # paths that hold code: a dir, or a file at the root
harness_gates()         { echo "..."; run <static gates>; }
harness_test_selected() { run <runner> "$@"; }           # ONLY these targets
harness_test_all()      { run <runner>; }                # --full

# optional - see "The selector" below
harness_select()        { ...; }   # stdin: the change set. stdout: targets, or FULL <reason>
HARNESS_FULL_PATHS="Cargo.lock **/package.json"   # any change here runs the full suite
HARNESS_SELECT_PATHS="tools/select/**"            # files the selector depends on beyond config.sh

# optional - see "Reuse after inert-only changes" below
HARNESS_REUSE_INERT_PATHS="reports/**"            # read from the default branch only
```

`run` is provided by the gate: it executes the command and hands back its exit
status, which is the only thing the verdict may depend on. It used to route
through [rtk](https://github.com/rtk-ai/rtk) when installed, to cut the output
reaching an agent's context - until a measurement in a consumer showed that
wrapper exiting 0 where the command exited 1, so a verification passed with a
broken typecheck. A project may still filter output inside its own `config.sh`;
what it may not do is return a status that is not the command's.

A successful run writes `.harness/stamp` - the **stamp**. The stamp is runtime
state: it is gitignored, and it is the only channel between the gate and the hook.
Since 0.29.0 it says **which tree was verified**, not only when:

```
norma.stamp/2
at=2026-12-04T17:00:00Z          # UTC
branch=<branch>                  # git symbolic-ref -q --short HEAD, or HEAD when detached
mode=selected|changed|full|docs-only|reused
profile=checks|scoped|full        # since 0.30.0; readers do not require it
selection=<the targets on one line, docs-only, or FULL <reason>>
target=<one line per target run; none for full and docs-only>
base=<the authority commit, or ->
tree=<the tree verified>
evidence=<the tree whose tests vouch for this stamp: the tree itself, or for reused the tree they ran on>
evidence_mode=<reused only: the mode that evidence ran in - full, selected or changed>
evidence_base=<reused only, since 0.31.0: the base the evidence's tests ran against>
run_id=<the run's id, or ->
```

A reused stamp keeps the `selection` and `target` lines of the evidence it stands
on, so a reuse of a reuse still names the tests that ran and the tree they ran on.
A fresh stamp has no `evidence_mode` line, exactly as before reuse existed, and no
`evidence_base`: a reuse reads its absence as the stamp's own `base`.

`profile` names the gate's decision and adds none: `checks` for `docs-only` - the
only profile that runs no test, and no broader than docs-only is - `full` for
`full`, and `scoped` for `selected` and `changed`; a `reused` stamp takes the
profile of the evidence it stands on. `verify --explain` prints the same name with
its reason, with one exception: with no selector enabled nothing defines what the
change requires, so there the profile it prints is `full` - the policy mode B of
`land` holds a stamp to - while a named run is still recorded as the profile it
ran. The header stays `norma.stamp/2`: every reader takes its keys by name,
so a stamp without the line - written before it existed - is read as before.

`base` is the commit this branch left the default branch at, found exactly as the
floor guard's `floor_base` finds it (`origin/HEAD`, `origin/main`,
`origin/master`, `main`, `master`, first that exists), or `-` when there is none.
No argument can set it. The verify event of the run carries the same `tree` and
`base` - that, and `mode`, is what associates the event with the stamp.

The name changed from `.harness/verified` on purpose. The 0.28.0 hook reads that
file with `cut -d'|'`, and a multi-line stamp under that name would read as a
selection that is never `docs-only`, silently switching its docs-only rule off -
and `.harness/` is per worktree, not per branch, so a branch still on 0.28.0 would
meet it. Under a new name the old hook finds no stamp and refuses, which is the
safe answer. A v2 run removes `.harness/verified`.

#### The identity, and what it does not cover

The tree is computed by copying the real index (`git rev-parse --git-path index`)
to a temporary index beside it - made with `mktemp`, so it is per run and per
worktree, and a split index still finds its shared part; an empty index when the
repository has none yet - then `git add -A` into the copy and `git write-tree`. It
is the tree git would commit if every non-ignored file were added: index, unstaged
and untracked alike. The real index is never touched. The copy keeps the stat
cache, so it costs one pass over the tree rather than a rehash - and it keeps the
index's own mtime (`cp -p`), which that cache depends on. Git rehashes an entry
written in the same second as the index ("racy git"); a copy that took a later
mtime would trust the cache for a file rewritten at the same size in that second,
and the stamp would name the staged blob while the tests ran on the rewrite.
Untracked files leave loose objects behind, which `git gc` removes once nothing
reaches them.

`.harness/` itself is taken out of the copy after the `add`. It is the gate's own
runtime state, written while the run is in progress (the run's events), and never
code; a repository whose `.gitignore` lost the line would otherwise fail every
verification against itself. It is removed after the `add` rather than excluded by
a pathspec, because `git add` exits 1 on a pathspec that names an ignored path.

A submodule is recorded at the commit **checked out in it**, whatever
`submodule.<name>.ignore` says. `git add -A` honours `ignore = all` and would keep
the commit the index has, while the tests ran against the checkout; so after the
`add`, every entry `git diff-files --ignore-submodules=dirty` still reports is
re-read with `git update-index`, which records the checked-out commit.

A nested repository **with no commit** (`git init vendor/x`) cannot be named in a
tree at all - `git add -A` fails on it - so the identity fails and the gate exits 2,
saying which directory and what to do: ignore it, or commit in it. 0.28.0 never
looked, so this is a tree 0.28.0 stamped and 0.29.0 refuses.

What the identity **is**: the content and mode of every non-ignored file. What it
**is not** - written here and printed by the gate under every stamp:

- ignored files (`.env`, `node_modules`, build caches);
- the toolchain and its version, the machine, the network, the clock;
- dirty submodule contents - a tree holds only the gitlink, the commit checked out;
- LFS objects - only the pointer;
- files a sparse checkout leaves out - `skip-worktree` with the file absent, so
  the tests and the tree agree that it is not there. An entry marked
  `assume-unchanged`, or `skip-worktree` with its file present, is **refused**
  (exit 2, no stamp): the tree would keep the indexed blob while the tests read
  the working copy. The gate names the paths and the way out -
  `git update-index --no-assume-unchanged` / `--no-skip-worktree`, or remove the
  file;
- the content of a nested repository - a gitlink, so a commit made in one during
  the run gives `tree_changed`.

It is evidence of *which code* was verified, not of an equivalent environment.
The gate needs a git checkout for it, and outside one it exits 2 - in 0.28.0 a run
with no repository could still stamp.

**Measured twice.** The identity is computed before the gates (T0) and again after
the tests and the floor guard (T1):

- T0 cannot be computed → exit 2, no stamp, event `outcome=fail reason=identity`.
  There is no fallback to file times, ever.
- T1 differs from T0 → a gate or a test wrote a non-ignored file. Exit 1, no stamp,
  the changed paths listed, event `reason=tree_changed`. A formatter in the gates
  that rewrites files, a snapshot updated by a test, a report written into a
  non-ignored directory: all fail here, on purpose - the evidence would describe a
  tree nobody tested. It is the main compatibility risk of 0.29.0, and the fix is
  to make the output ignored, or to keep what was written and verify again.
- A file modified and restored while the tests ran is **not** caught: T0 equals T1
  and the tests saw other content. Catching it would need a filesystem monitor.

**Cost, measured on 2026-12-04 on an Apple M1** (T0 + T1 together, as the gate
pays them; three rounds of five runs on a warm cache, the median of each round):

| Repository | Files in the tree | T0 + T1 |
|---|---|---|
| norma | 112 | 187 ms (184-204) |
| a scratch clone of a consumer (aqorin) | 9,959 | 351 ms (348-384) |

On a tree as small as norma's the cost is the git processes - ten, and four more
in a repository with a submodule, whose correction stats the tree a second time -
not the tree. The submodule check and `cp -p` added about 30 ms on norma and 40 ms
on the clone to the first measurement (140 and 308 ms).
A clone has no ignored build output; in a real checkout git does not descend into
a directory ignored as a whole (`node_modules/`, caches), but that case was not
measured. A failure to
compute it refuses; it never degrades to something cheaper.

#### The stamp's lifecycle, and concurrent runs

**One gate run at a time per worktree** (#59). `.harness/verify.lock` is a
directory: `mkdir` is the atomic claim, so of two runs at the same instant exactly
one creates it and the other **refuses** - naming the holder's pid and the path -
rather than waiting or racing. The holder writes its pid inside and only the
holder removes it, in the trap. The state is per worktree, so two checkouts, or
two `git worktree`s of one repository, never see each other's lock; `--floor` and
`--files` only read - `land` and `doctor` call them - and do not take it. A lock
left by a `kill -9` is recovered on the rule the temporary-file sweep uses: `kill
-0` answering "No such process", and nothing else. A live pid, a lock with no
readable pid, or a probe that fails for any other reason is never displaced; the
refusal names the path so a human can remove it.

The scheme still rests on one property: **a stamp is a claim about the tree it
names, and the hook accepts only content that matches that tree**. The lock is what
keeps the claim's other fields from describing two different moments: before it
publishes, a run re-checks that the authority commit, that commit's
`scripts/harness/config.sh` blob and the `run_id` in `.harness/run.json` are what
they were when it started, and publishes **nothing**, with the reason recorded,
when one of them moved - `authority_changed`, `config_changed` or `run_changed`,
beside the tree check below (#59).

1. **A verification that starts removes the stamp**, once the lock is its own and
   before anything runs - a failed, refused or interrupted verification leaves
   **no** stamp of its own, never an older one that predates the failure (in 0.28.0
   the old stamp survived a failure). A run refused for its arguments - no target, a bad
   target, a `--docs-only` over a path that needs tests, a `--changed` with no
   selector or nothing changed, a `--reuse` whose evidence does not hold - leaves
   the existing stamp alone, and so do `--floor`, which `land` runs, and `--files`.
   A `--reuse` that starts **takes** the stamp instead of removing it - one rename,
   to a name of its own (`.harness/stamp.held.<pid>.*`) - and every start removes
   what any reuse holds; see the reuse section below.
2. **Temporary files are per run**, made with `mktemp` and carrying the pid in their
   name: the temporary index and the list of submodules it corrects, beside the
   index; the stamp draft in `.harness/`. A trap on `EXIT INT TERM HUP` removes them. A `kill -9` can leave one; the next run
   removes the ones whose process is gone (`kill -0` says "no such process") and
   leaves any other alone - a live run's, or one it is not permitted to signal. Nothing
   ever reads a draft.
3. **Publication is a rename** within `.harness/`, done while the run still holds
   the lock: atomic on one filesystem, so a reader sees the old stamp, the new one
   or none - never half of one.
4. **A stamp is published only if T0 = T1**, and only if the authority, its
   `config.sh` and the task run are unchanged since the start.
5. **The reuse's concurrency check stays as defence in depth.** With the lock no
   second run starts here, so what it guarded against now needs a lock removed by
   hand, or the held file removed directly - cheap enough to keep, and kept. A
   reuse publishes nothing if the evidence it took went while it ran.
6. **Worktrees are independent**: `.harness/` is under each worktree's top level,
   and the temporary index under each worktree's git dir.

#### The floor guard

Once the tests are green, the gate reads the change for the moves that make a
check pass without making the code work, prints them, and records them against the
run. It refuses nothing.

| kind | what it looks for | where |
|---|---|---|
| `skip` | a skip or focus marker added: `.skip(` and `.only(` on a test framework's receiver (`describe`, `it`, `test`, `context`, `suite`, `bench`, `specify`, `experiment`, `module`, `QUnit`, the `t` of node:test, tap and Ava, mocha's `this`, through chains like `test.describe` and namespaces like `Deno.test`), `xit(`, `@pytest.mark.skip`, `t.Skip(`, `#[ignore]`, `@Disabled`... | test files |
| `suppression` | a suppression comment added: `@ts-ignore`, `eslint-disable`, `# noqa`, `// ignore:`, `#[allow(`, `istanbul ignore`... | `HARNESS_CODE_PATHS`, Markdown excluded |
| `stub` | "not implemented", `NotImplementedError`, `todo!()`, a one-line empty `catch`, `except: pass` | the same, test files excluded |
| `deleted_test` | a test file removed - empty and binary ones included - or renamed to a name that no longer reads as a test, which stops it running just the same | test files |
| `assertions` | more assertion lines removed than added, net, in a test file that stayed | test files |
| `gate_config` | `scripts/harness/config.sh` modified - the one place a gate can be removed | that file |

A **test file** is recognised by name - a `test/`, `tests/`, `spec/` or
`__tests__/` directory, `*_test.*`, `*.test.*`, `*.spec.*`, `test_*.py`,
`*Test.java` and its siblings - because nothing in the config contract says where
tests live, and adding a field for it would ask every consumer for a decision to
save a heuristic a few misses.

Four decisions, each one load-bearing:

- **It warns; it does not refuse.** A test can change legitimately when the
  specification did, and a heuristic that blocks on a false positive is how a
  team learns `--no-verify`. The events it records are what will say whether it
  is precise enough to block. Measured on 2026-10-07, before it shipped, against 28 merged pull
  requests of three consumer repositories: three of them reported anything, five
  findings in all, and every one a real move - three `eslint-disable-next-line`,
  a modified `config.sh`, and a test file that lost 54 assertions net when they
  moved into a helper the name heuristic does not count as a test. Real is not
  the same as wrong: that last one is a refactor, and only a reader can tell.
  When it does block, a lowering will be accepted with
  `verify --accept-weakening "<reason>"`, recorded in the stamp and the run - a
  reason cannot live on the line, because a deleted file has no line to carry it.
- **Against the branch point, not the last commit.** The base is the merge base
  with `origin/HEAD`, `origin/main`, `origin/master`, `main` or `master`, first
  that exists, and the change is everything since it: committed, staged,
  unstaged and untracked. What the default branch already had is not this
  change's doing. With no base at all it says *could not check* and records
  `outcome=unchecked` - never a clean result it did not earn.
- **The patterns live in the gate, not in the profiles.** A profile becomes the
  project's `config.sh` on the first write and never receives an upgrade, so
  patterns kept there would never reach a project installed before them. In the
  gate they arrive with `norma upgrade`, like every other fix to it.
- **Its patterns cannot match their own source.** Each one is written `ski[p]`
  where `skip` would do. norma keeps the gate inside a code path, and so may any
  project; a guard that reports itself is a guard people learn to skim.

What it misses, known and accepted while it only warns:

- **Tests the name heuristic does not see** - Rust unit tests inside `src/*.rs`,
  Python's `tests.py` and `conftest.py` - so a skip marker there goes unread, and
  assertions moved into a helper count as removed.
- **Markers with no pattern yet** - Dart's `@Skip(`, Playwright's
  `test.fixme(`, Deno's `test.ignore(`, Vitest's `skipIf(`,
  `@unittest.expectedFailure`. Adding one is a line in the gate and a test.
- **A skip on a receiver it does not know.** `.skip(` and `.only(` count only on
  the test frameworks' own names - the receivers, namespaces and modifiers listed
  beside the pattern in the gate - because on any other object they are the code
  under test: a Godot consumer's `Tutorial.skip(s)` sent a clean pull request to
  its owner until 0.27.1. What the list does not name goes unread: a suite the
  test names itself (uvu's `const API = suite(...)`, an alias of `test`), Japa's
  trailing `).skip(`, Ava's `t.is.skip(`, and a modifier after the marker
  (`test.only.each(`, `describe.skip.each(`), which the broader pattern before it
  missed too. A marker split from its receiver goes unread as well -
  `describe .skip(`, or a chain whose line starts at the dot - which the broader
  pattern did catch: the receiver has to sit right before the dot, on the same
  line.
- **A receiver it does know can still be the domain's.** `it` in a Kotlin or
  Groovy lambda, or a variable named `t` or `module`:
  `tutorials.forEach { it.skip(s) }` in a Kotlin test is reported. Under
  `Landing: agent` that hands the pull request to the owner, which is the side a
  doubt falls on.
- **The assertion count is lexical.** Any line in a test file mentioning
  `assert` counts, a comment included, so the net figure is a prompt to look,
  not a measurement.
- **A file name holding a tab, a quote or a newline** stays quoted in the diff
  and matches nothing. Spaces and non-ASCII names are read: the diff's prefixes
  and `core.quotepath` are pinned, so a user's git config cannot reshape it.
- **Cost grows with the change.** One `git diff` for the branch plus one per
  untracked file, after the tests. It cannot change the verdict; on a tree with
  thousands of unignored files it can make the gate slower.

`scripts/harness/verify --floor` runs the guard alone: no gates, no tests, no
stamp and no record - an existing stamp is left in place - exiting 0 clean, 1
with findings and 2 when it could not check. It exists for the adversarial
review, which may not read the author's run log but can ask the diff the same
question.

#### The impact map *(0.30.0)*

A project with no `harness_select` of its own can select declaratively:
`impact.map` at the root - elsewhere if the authority's `config.sh` sets
`HARNESS_IMPACT_MAP` - maps path globs to use cases and use cases to the
targets that prove them, with a `floor` for paths that reach none. Its format is
the comment above `IMPACT_AWK` in `core/verify`. `HARNESS_IMPACT_MAP` is the path
as git names it, from the root: any other spelling, `./maps/area.map` among them,
enables no map, and a named run then needs the whole suite *(0.31.2)*. It plugs into the selector
contract below unchanged - its answer is targets or `FULL <reason>`, validated
the same way - and is enabled only by the authority holding it. The map is read
on both sides, the authority's and the working tree's, and the selection is
their **union**, so a change can only add to its own obligations:

- a code path no rule of the authority classifies is `FULL unmapped:<path>`,
  unless a working-tree rule names use cases for it (that raises the bar);
- **under mode B** *(0.31.2, decision Dec-1)* - the authority's
  `HARNESS_LAND_VERIFY=local` - a path of the change that is not code and is not
  documentation the authority declares (below: off `HARNESS_DOCS_ONLY_PATHS`, or
  on it and excluded) is `FULL unmapped:<path>` too, **whatever a rule of either
  map says about it**: the map knows the code, and a base `NONE` would otherwise
  send a fixture a test reads to the floor. Before 0.31.2 such a path beside code
  was left out of the map's question altogether, and `land` merged a selection
  that never ran the test reading it. `--explain` names each one and the two ways
  out: declare it documentation, or make it code (`HARNESS_CODE_PATHS`) and map
  it. A change with no code at all is the docs-only rule's, as before.
  **Only the built-in map does this.** A project's own `harness_select` is asked
  as before and answers for every path it is given, code or not - under mode B
  that function is the one place a non-code path's tests are decided. And it
  binds from the moment a gate that has it is the authority's: `land` asks the
  base's gate, so the pull request that brings it in is still judged by the gate
  it replaces. Under `--reuse`, the selector is asked about the change now, so
  an inert path that is not declared documentation requires the full suite, and
  a selection cannot be reused across it - a `--full` can;
- `NONE` - the path reaches no use case - counts only in the authority's map,
  and runs the floor: with no floor there, `FULL floor:<path>`;
- a map that cannot be read whole is `FULL invalid_map:<side>:<line>`;
- the map itself is a relevant path: never documentation, and a change to it
  selects what its touched lines name - a touched `FULL` or `NONE` rule is
  `FULL impact_map:<line>`.
- `sections <path>` names one exact file whose own diff decides instead: every
  hunk must sit inside one `if want ...; then` ... `fi # want ...` section body
  on each side, and the hunk selects the groups those sections name, plus
  `partition` (the suite's own check that its groups add up). Anything a diff
  cannot place inside exactly one section - a marker, a line outside every
  section, a range over two, an added, deleted or binary file, a failing diff, a
  group the suite does not list - is `FULL sections_<why>:<path>`. So is a hunk
  whose changed lines could move code between groups while the markers still read
  as body - one naming the guard or the selection, or opening and closing more
  conditionals than it balances - which is `FULL sections_guard`; the selector is
  conservative on purpose, since under-selecting is the failure to avoid, and an
  occasional full run is the price. Nothing of the file is executed before every
  hunk is placed, so what runs is the authority's own preamble. A **selection is
  a claim about where the change is**, never a firewall: state a group leaks to
  the next one - a `cd`, an `export`, a cleanup a group removed - is caught only
  by a full run. Only the authority's map may declare one, and a touched
  `sections` line is itself `FULL impact_map:<side>:<line>`.

`verify --explain` prints, per changed path, the use cases each side's map
gives it and why, then the selection `--changed` would run - with no gates, no
tests, no record and the stamp left alone - and `profile: <name> - <reason>`.

#### The selector

Optional, and binding once enabled. A project that defines `harness_select` in
`config.sh` gets `verify --changed`: norma computes the change, the project's
selector says which targets it needs, and norma applies the guarantees around that
answer and records it. Which tests a change needs is the selector's call; norma
computes no dependency graph.

**Trusted configuration.** A change must not be able to narrow its own run, so
what enables the selector, and the lists that raise the bar, are read from the
**authority commit** - the one the stamp records as `base`, found by
`authority_base` - before the working tree's `config.sh` is sourced.

**Which commit is the authority, when a merge is being made.** Everywhere else it
is where this branch left the default branch, `merge-base(<default>, HEAD)`. A
merge commit is the one commit that cannot be verified under the policy it
introduces: it does not exist yet, and `HEAD` is still its first parent, so that
merge-base is the policy the merge is about to **replace** (issue #51 - a merge
bringing in a stricter `config.sh` was judged by the old one, and the hook accepted
a stamp made against it, because the old base is an ancestor of `HEAD`). So while
`MERGE_HEAD` exists the two bases are both computed -
`A = merge-base(<default>, HEAD)` and `B = merge-base(<default>, MERGE_HEAD)` - and
the authority is **whichever descends from the other**: the newer policy, which is
the one the commit will have. When neither does - the two histories share no
ancestor, or an octopus merge names more than one head - **no answer is the honest
one**: the authority is `undetermined`, the run is the **full suite**, recorded as
`FULL merge_undetermined` with no `base`, and never the weaker of the two. The
hook computes the same thing the same way, byte for byte, and refuses a stamp whose
`base` is not that authority: "verify again: this merge brings in <B>'s policy".
`--files` and `--reuse` need an authority to answer at all, so under `undetermined`
they refuse and point at `--full`. A merge of a branch that brings in no newer
policy - two branches off the same default commit - has `A = B`, so nothing
changes for it.

- **The lists are literal.** `HARNESS_CODE_PATHS`, `HARNESS_FULL_PATHS` and
  `HARNESS_SELECT_PATHS` are each one double-quoted line, `NAME="a b c"`, read with
  `sed` - by the gate and by the hook alike, so the two cannot read one list two
  ways - and expanded under `set -f`, so `*.lock` stays a pattern. A list whose
  evaluated value differs from its literal one (`HARNESS_FULL_PATHS="$LOCKS"`, a
  second assignment) is refused, exit 2, naming it. In the working tree always; in
  the authority except under `--full`, which narrows nothing and is how the change
  that fixes it gets verified.
- **The lists are trusted ∪ working tree**, all three. An entry removed in a change
  still counts, one added in it counts too; the working tree's `config.sh` is
  sourced with them unset, so nothing the caller exported reaches them.
- **Enabled** means the authority's `config.sh` defines `harness_select` - or,
  *(0.30.0)* defining none, the authority holds an impact map (below) - and only
  an authority can say so. Finding out means evaluating it, which happens in a
  shell of its own: `env -i` with a fixed `PATH=/usr/bin:/bin`, so nothing the
  caller exported reaches it, in an **empty temporary directory**, so a file it
  sources by a relative path is not there - the branch's copy of it is never read.
  Defining `harness_select` in a change does nothing until the change is on the
  default branch; removing it touches `config.sh`, which runs the full suite. With
  no authority commit nothing is enabled: `--changed` refuses and a named run runs
  what was named.
- **Fail closed.** That shell prints what it found and a last line saying it got
  that far. Anything short of it - an `exit`, `set -u` meeting an unset name, a
  sourced file that is missing - is a **trust error**, recorded as `trust=error`.
  A trust error narrows nothing: a change runs the full suite as
  `FULL trust_error`, named run or `--changed`, and since 0.31.1 that includes a
  change that needs no tests - what the authority declares documentation is not
  known, so nothing is, and `--docs-only` refuses. The mandatory triggers are still
  judged first, from the literal lists. Four cases, kept apart: a `config.sh` that
  evaluates and leaves `HARNESS_LAND_VERIFY` unset or `ci` (mode A: docs-only from
  the code paths); one that evaluates and sets it to `local` (mode B: docs-only
  only as declared, below); one that does not evaluate (a trust error: no
  docs-only); and no authority commit, or one with no `config.sh` yet - a first
  install, which touches `scripts/harness/` and runs the full suite anyway (no
  policy to lose: docs-only from the code paths). So **`config.sh`'s top
  level must be self-contained**: a function may source a file when it is called,
  and then reads the working tree's copy - list it in `HARNESS_SELECT_PATHS` - but
  a `config.sh` that sources a file at its top level gets the full suite from
  `--changed`.
- **Decided before `config.sh` is sourced.** `config.sh` runs in the gate's shell
  and can redefine any function in it - `grep`, `git`, the gate's own. So T0, the
  change set, the verdict on it (a trigger, nothing that needs tests, or a
  question for the selector) and the `--docs-only` judgement are reached before
  it is sourced, and held read-only: assigning one fails the run, with no
  stamp - exit 1 under bash 3.2 too, `/bin/sh` on macOS, whose exit trap sees
  a status of 0 after a fatal error and would otherwise pass it on.
- **What `config.sh` can still do, and what holds against it.** It is the
  project's code, run in the gate's shell, so from the moment it is sourced -
  as at any time since 0.28.0 - it can replace whatever runs after that: call
  `exit_ok`, define `harness_test_all` as a no-op, redefine the T1 check. CI's
  `--full` sources the same branch's `config.sh`, so CI is no defence against
  a hostile one. There is no sandbox in this version. What holds is in two
  parts:
  - *mechanical*, whatever the agent intends: the trusted lists, the change
    set and the verdict, computed before `config.sh` is sourced and held
    read-only; a trust error that fails closed; and the hook's checks at
    commit time;
  - *the trust model*, which rests on the agents and humans: a change to
    `scripts/harness/config.sh` is a mandatory trigger, the floor guard names
    it, and it falls under the Deep/owner review that `scripts/harness/**` and
    the owner paths get. Integration is controlled by `land` and the review
    statuses. CI catches only what the change's own `config.sh` does not
    disable.
- **The selector that runs is the working tree's.**

**The change set** is one function, `change_set`, and `verify --files` prints it:

```
git -c core.quotepath=true diff-tree -r --name-status --no-renames --ignore-submodules=none <authority> <T0>
```

- It is the change of exactly the tree that will be stamped: committed, staged,
  unstaged and untracked-but-not-ignored alike, a submodule's moved pointer
  included.
- A rename is a `D` of the old name and an `A` of the new one, deletions are
  listed, and a special name is in git's C quoting.
- `--files` writes no stamp and leaves the existing one alone; with no authority
  commit it refuses (exit 2).

**The verification-relevant set** is one reading, shared by `--docs-only`, by
`--changed` and by the hook's docs-only rule:

- a `HARNESS_CODE_PATHS` prefix (a directory, or a file at the root);
- `scripts/harness/**` and `.githooks/**`, built in;
- a `HARNESS_FULL_PATHS` or `HARNESS_SELECT_PATHS` pattern.

The impact map counts as code to both *(0.31.2, H-1)*: to the gate when the
authority enables it, to the hook always - `impact.map` and the path
`HARNESS_IMPACT_MAP` names, as git names it - so a map staged after a
`--docs-only` run that judged only part of the change is refused at the commit.
What the gate reads and the hook does not is the authority's policy: under mode B
its `HARNESS_DOCS_ONLY_PATHS` and what no list can declare, and after a trust error
no docs-only at all. The other way round, the hook counts the map even where the
gate enables none - a project with its own `harness_select`, say.

The pattern lists - full, select, docs, inert, and `land`'s - use one syntax, by a copy of `land`'s `path_regex` (a
test keeps the copies identical). `HARNESS_FULL_PATHS` and `HARNESS_SELECT_PATHS`
are matched without regard to case; `HARNESS_DOCS_ONLY_PATHS` and
`HARNESS_REUSE_INERT_PATHS` with regard to it. The syntax looks like GitHub's glob
syntax and is not quite it: `*` is any run of characters but `/`, `?` exactly one
character but `/`, and `**` crosses `/` - so `*.lock` is a lockfile at the root,
and `**.lock` or `**/*.lock` is one anywhere. Every other character is literal,
`+`, `{}` and `!` included - but for `[` and `]`, which no list accepts.

**No brackets** *(0.31.2, A5)*. Every list read with `path_regex` - the full,
select, docs, inert, owner, deep and quick review lists and `HARNESS_LAND_NO_CI` -
refuses `[` and `]`: a pattern holding either is one that cannot be read, and
every caller fails closed on it, as it always did on an unclosed `[` - the full
suite, a deep review, the owner's merge, no docs-only, no reuse. Before, a
balanced `[...]` passed to grep as a character class: `docs/[a-z]*` declared more
than it said, and a literal Next.js `app/[slug]/page.tsx` matched nothing, so the
trigger or the protection it was written for never fired. Neither a class nor an
escape is supported; `?` stands for one character - `app/?slug?/page.tsx`.
`norma doctor` names the list and the pattern, and the way out depends on the
list: in one that asks for more - full, select, owner, deep - a `?` or `*` only
asks for more still; in one that lets a path through with less - docs, inert,
quick, `HARNESS_LAND_NO_CI` - it would let more through, so each name is written
out instead (`**.md **.MD`, not `**.[mM][dD]`). Compatibility: no list known to
us holds a bracket; one that does stops narrowing anything until it is
rewritten, and says so. The case to know is `HARNESS_LAND_NO_CI` copied from a
`paths-ignore` that uses a class, which GitHub reads: `land` then merges nothing,
the pull request that fixes `config.sh` included, as the list is the default
branch's - that one is merged by hand. `HARNESS_CODE_PATHS` is unaffected - its entries are literal paths,
escaped, never patterns - and so is the impact map, whose globs already refused
`[`, `]`, `\` and `^`.

**Docs-only under mode B: declared, not inferred** *(0.31.1, decision D8 kept)*.
"No verification-relevant path" is a reading by exclusion: whatever is not code
nor a full trigger needs no tests, so a manifest, a lockfile, a fixture, a
migration, a schema or a document a test reads passes as documentation unless the
project happened to list it in `HARNESS_FULL_PATHS`. Under mode B `land` merges on
the gate's word alone, so there the gate asks for a declaration as well:

- **The list is `HARNESS_DOCS_ONLY_PATHS`, the authority's alone** - read in the
  trusted read's shell, never from the working tree, like the inert list it is
  kept apart from: declaring a change documentation and declaring that a change
  leaves earlier evidence standing are different contracts. A branch cannot
  declare its own; a change to `config.sh` is a full trigger anyway. Matched with
  regard to case, the narrower reading, and in the syntax of the other lists: an
  entry matches paths, so `docs/` matches nothing - write `docs/**`.
- **Mode B is the authority's `HARNESS_LAND_VERIFY=local`**, read the same way.
  After a trust error it cannot be read, and its text is not parsed in its place:
  any trust error leaves no docs-only (above), mode B or not. `--explain` and
  `--changed` give `FULL trust_error`, and `--docs-only` refuses saying why. How
  a run started and what trust it had are kept apart: a fallback is recorded as
  `FULL trust_error`, and a `--full` somebody asked for as `FULL --full`, with
  `trust=error` in its event either way. Neither stands in for the policy: `land`,
  unable to evaluate that `config.sh` either, leaves the merge to the owner.
- **It judges the whole change**, from the authority to the tree being verified -
  what `land` judges - including under `--docs-only` with something staged: the
  staged shortcut would let a commit through that `land` then refuses.
- **Every changed path must be on the list**, and **none may be excluded**,
  whatever the list says: verification-relevant (code, the harness, the hook, a
  full trigger); named like a test (the floor guard's names); or a **policy
  file** - `land`'s `HARNESS_OWN_PATHS` and `**/REVIEW.md`, the same words in the
  gate's `VERIFY_POLICY_PATHS`, which a test keeps equal. No list, or an empty
  one: nothing is documentation under mode B.
- Otherwise the selection is **`FULL docs_undeclared`**, a mandatory trigger like
  any other: `--explain` prints it with the paths not declared and the way out,
  `--changed` runs the full suite and says why, `--docs-only` refuses naming them,
  and `land` requires a `full` stamp. A pattern that cannot be read is
  `FULL docs_unreadable`. A declared change prints
  `docs-only - declared: every changed path is on the default branch's
  HARNESS_DOCS_ONLY_PATHS`, the one docs-only line `land` takes untested.

**The gap this leaves, documented rather than closed** *(0.31.1)*. Outside mode
B, `--docs-only`, `--changed`, the selector and the hook's docs-only rule still
read docs-only by exclusion, as above; and the `checks` profile is that same
outcome, not the "demonstrably inert" tier of the 0.30.0 proposal (§4.3). That
tier's fixed exclusion list (manifests and tool configuration at any depth,
`.gitignore`/`.gitattributes`, `openspec`, the impact map), `HARNESS_SHIPPED_PATHS`
and the search for references were phase F3, which was never implemented. Under
mode A, CI runs on the pull request whatever the local gate said - but what it
runs is the project's workflow: with the `--changed` recipe of
`docs/02-flows.md` ("Wiring CI") it runs the same selection, and the full suite
runs only after the merge - on the push to the default branch, nightly, on a
release - unless the pull request's CI runs `--full` itself. Under mode B, the list above stands in for F3
**only for a change with no code**. In a change that touches code, a path beside
it that is neither code nor declared documentation - off the list, or on it and
excluded - is seen by the selector alone - besides `HARNESS_FULL_PATHS`:
the built-in impact map makes it `FULL unmapped` since 0.31.2, and a project's
own `harness_select` answers for it as it decides.

**`verify --changed`, in order:**

1. Not enabled: refused, exit 2.
2. No authority commit: refused, exit 2 - there is no change set and nothing is
   enabled. The change set empty: refused, exit 2 - nothing to verify. A git
   error: `FULL git_error`. An authority that is `undetermined`, because a merge
   joins two histories with no ancestor in common: `FULL merge_undetermined`,
   before anything is read - there is no base to compute a change set against, and
   evidence for that commit has to be enough for whichever policy it turns out to
   have. A named run under the same authority runs the full suite too.
3. **Full triggers, before anything can narrow the run.** A changed path under
   `scripts/harness/` or `.githooks/`, or matching `HARNESS_FULL_PATHS` or
   `HARNESS_SELECT_PATHS`: `FULL <that path>`.
4. Only then: no verification-relevant path is a docs-only run - static gates
   only, **recorded as `mode=docs-only`**, so the hook's docs-only rule sees it for
   what it is. **Under mode B** *(0.31.1)* - the authority's
   `HARNESS_LAND_VERIFY=local` - it is one only when every changed path is also on
   the authority's `HARNESS_DOCS_ONLY_PATHS` and none is excluded (below);
   otherwise `FULL docs_undeclared`, naming the paths.
5. `harness_select`, the change set on stdin. Its answer is validated, and
   anything that fails the validation runs the full suite with a reason:
   - a non-zero exit: `FULL selector_failed`;
   - empty output: `FULL selector_empty`;
   - a line that is empty, starts with `-`, holds a control character, or a
     `FULL` that is not alone or has no reason: `FULL selector_invalid`;
   - `FULL <reason>`, alone: `FULL <reason>`;
   - enabled by the authority and not defined here: `FULL selector_missing`;
   - the authority's `config.sh` could not be evaluated: `FULL trust_error`,
     before the selector is asked.
6. The gates, then the targets - one argument per line of the answer - or the full
   suite. Every fallback is printed (`harness: the selection falls back to the
   full suite: FULL <reason>`) and recorded as `mode=full`,
   `selection=FULL <reason>`. A full suite that fails is a failed run: exit 1, no
   stamp.

**Named targets** are validated like the selector's answer, enabled or not: none
empty, none starting with `-` (`--passWithNoTests` is not a target), no control
characters or newlines (a newline would forge a stamp line), and not `FULL` -
`--full` asks for that. A bad one is refused, exit 2, before the run starts. While
a selector is enabled, `verify <targets>` runs **named ∪ computed** after the same
steps 2-5: targets are opaque, so norma never assumes a name covers what the
selector requires, and there is no way to run less than it demands. A computed
`FULL` runs the full suite. With nothing verification-relevant in the change, the
named targets run alone.

**Recorded.** The verify event gains `source` (`named`, `changed`, `full`,
`docs-only`), `named` and `computed` (counts, or `FULL`), `full_reason`, `trust`
(`authority`; `worktree` when there is no authority commit; `error` after a trust
error) and
`policy=same|changed`; `base` and `tree` were already there. A selection ends with
`harness: a selection of N targets against <base>, not the full suite` - "passed"
is never said of a check that did not run.

**What stays the project's.** A runner that exits 0 when a target matches no test
turns a wrong target into a silent pass - `cargo test <filter>` does, and the
profiles say so. A selector should end in `FULL unknown:<path>` for anything it
does not recognise: norma enforces the triggers it can know and the shape of the
answer, not the mapping. Local and CI runs can differ in their base (a stale local
origin only widens the change set) and in untracked files (CI has none); both are
recorded. The widening is about the change set, not the policy: a stale origin also
makes the authority commit older, and with it the policy applied. Fetch before
verifying a merge.

**A change that weakens what "full" means.** Running `--full` proves a change
passes **its own** full suite. A change to `harness_gates`, `harness_test_all`,
the runner's configuration or anything else the suite is made of may lower the bar
it is measured against, and running it cannot show that.

- Guaranteed mechanically: a change to `config.sh`, `scripts/harness/**` or
  `.githooks/**` is never verified by a selection, nor by `--docs-only`; it runs
  the suite as the change defines it. `verify` compares `config.sh` with the
  authority's copy, and when they differ it says the commands run are the
  change's own and records `policy=changed`. The floor guard still reports the
  skips, suppressions and removed assertions it detects.
- Not guaranteed: that the new full suite is as strong as the old one. A runner
  config that excludes a directory, or a gate that loses a step, passes all of
  the above. Judging that is a reviewer's job - and the owner's, where the project
  keeps those paths for the owner.

**Whether the hook is armed** is one check, in the gate:
`scripts/harness/verify --check-hook` - no gates, no tests, no record, the stamp
left alone - exits 1 and says what is wrong when `core.hooksPath` is not
`.githooks` (unset, an absolute path - another checkout's hook, which a linked
worktree does not share - or a path that does not exist), or when the pre-commit
or the pre-merge-commit at the directory git actually runs hooks from is missing
or not executable. That directory is `git rev-parse --git-path hooks`, which
follows `core.hooksPath` when set, falls back to the common `.git/hooks` when not,
in a linked worktree too, and so catches a sparse checkout that leaves
`.githooks/` out: git then commits with no hook at all. A run that finds the check
failing prints one line ending "run 'norma doctor' for the full diagnosis" and
verifies all the same; `norma doctor` reports the check's own findings, and the
one about `pre-merge-commit` as a **warning** rather than a blocking problem.

#### Reuse after inert-only changes

`scripts/harness/verify --reuse` lets a verification stand after a change that
touched only paths nothing tests - a report, a run summary, an archived change
folder. It runs the static gates on the current tree, and T0/T1 as always, and
**no test**. Off until the project declares `HARNESS_REUSE_INERT_PATHS` in
`config.sh` on the default branch; empty is the default.

**What is reused: the stamp on record, and nothing else** - no cache, no event, no
earlier stamp. Its tests vouch for a tree, its `evidence`; the reuse vouches for
the current tree only when every one of these holds. Each is judged before the run
starts, so a refusal leaves the stamp as it was (exit 2), and nothing is recorded:

- **Evidence identity.** A v2 stamp of tests: `full`, `selected` or `changed`,
  with `evidence` equal to its own `tree`; or `reused`, with an `evidence_mode` of
  one of those three. Not a 0.28.0 stamp, which names no tree; not `docs-only`,
  which ran no test - a `--changed` that fell to docs-only is recorded as one. The
  evidence tree must still be in the repository's objects: `git gc` removes
  unreachable trees.
- **Same branch, same base.** The stamp's `branch` is the current branch. Its
  `base` is not `-`, is an ancestor of `HEAD` - or, while a merge is in progress,
  of `MERGE_HEAD`, because the authority the merge brings in is in neither `HEAD`
  nor this branch until the merge commit exists - and **is the authority commit
  now**, or one it descends from **when everything that came in between is
  inert** (0.31.0; narrowed in 0.31.1). The authority's `config.sh` is the policy,
  so an unchanged base is an unchanged policy. A base that moved on stands only
  when every path that differs between the two bases is **in the authority's
  `HARNESS_REUSE_INERT_PATHS`**, and neither code, nor a full trigger, nor the
  harness or the hook - `config.sh`, and so the policy, among them - nor a policy
  file, nor named like a test, whatever the list says: the same two conditions as the change's
  own paths below. A documentation pull request that lands first then costs a
  merge and a reuse, not a rerun; code that landed refuses, naming it, because two
  changes that each pass alone can break together without touching each other's
  lines. *0.31.0 took anything that needed no tests - the `--docs-only` reading -
  and so a dependency bump, a fixture or a schema outside the code paths came in
  under tests that never saw it; 0.31.1 asks the list for every one of them.*
  What came in is measured from the base the tests ran against - `evidence_base`,
  which a reuse carries - so a second move is judged from there too, everything
  both moves brought in included. A path both the base and this change touched
  is held to the list like any other: none escapes it, overlapping or not. A base
  the authority does not descend from refuses.
- **Trust.** The inert list is read only from the authority's `config.sh`, in the
  trusted read's shell - never from the working tree, which can neither declare
  nor widen it. With no authority commit, or after a trust error, there is no
  list, and `--reuse` refuses.
- **Inert, every path.** Every path that differs between the evidence's tree and
  the current one matches the list (GitHub's syntax, `path_regex`, matched with
  regard to case - a narrower reading than the triggers'), and none is
  verification-relevant - code, `scripts/harness/**` (so `config.sh`),
  `.githooks/**`, `HARNESS_FULL_PATHS`, `HARNESS_SELECT_PATHS`, trusted ∪ working
  tree - nor a policy file (0.32.1), nor named like a test (the floor guard's
  names), **whatever the list says**. The policy files are the ones no list can
  declare documentation either, `VERIFY_POLICY_PATHS`: `docs/harness/**`,
  `AGENTS.md`, `CLAUDE.md`, `REVIEW.md`, the agents' own settings, the CI. Those
  names match in any directory and ignoring case, as everywhere else the gate reads
  them, so a report called `review.md` is one of them: give it another name. *Until
  0.32.1 a list wide enough to match one - `docs/**`, `**/*.md` - let it through on
  tests that ran before it, in every mode, from the branch or from the base.* An
  empty difference refuses: there is nothing to reuse the evidence for.
  The refusal names each path and why.
- **The selection still covers the change.** Full evidence covers anything. A
  selection is reused only while a selector is enabled: it is asked about today's
  change set, and its answer must hold no `FULL` - nor may a mandatory trigger be
  in the change - and be a subset of the evidence's `target` lines. A named
  selection with no selector enabled defines no required set, so there only full
  evidence is reused. A selector that fails, answers nothing or answers badly
  refuses.

Every refusal prints the ordinary verification to run instead - the evidence's own
`--full`, `--changed` or targets.

**Lifecycle and concurrency.** A reuse that passes those checks starts: it
**takes** the stamp - `mv` to `.harness/stamp.held.<pid>.*`, so of two runs only
one can - and checks it is the very stamp it judged. Every run that starts, a reuse
included, removes the stamp, then whatever any other run holds, then the stamp
again. A reuse publishes its stamp only while what it holds is still there, and
looks once more after the rename, removing what it published if it is gone. That
order needs no lock: a run that started after the reuse took the evidence removes
what it holds before the reuse publishes - so it publishes nothing, exit 1,
`reason=withdrawn` - or removes the stamp it published. So a failed run, or one
still in progress, leaves no stamp of its own and none older, and evidence is
never published again after a run that started removed it. What that does not
stop is a run that started earlier and finishes later: it publishes its own stamp,
a true claim about the tree its tests ran on, and a reuse may then stand on it -
the interleaving the design already accepts (point 5 of §1.5 in
[`proposals/0.29.0-adaptive-verification.md`](proposals/0.29.0-adaptive-verification.md)).
A reuse whose gates fail or whose tree changes under it ends like any run that
started: exit 1, no stamp. One that is interrupted exits 129, 130 or 143 for HUP,
INT or TERM, and leaves no stamp either. That holds even while it renames its
stamp into place: the shell holds the signal until the rename is done, and the
trap then removes the stamp. The trap ignores a second signal while it cleans up,
so a double Ctrl-C cannot cut that removal short. A `kill -9` can leave a held file; nothing reads one,
and the next start removes it.

**Recorded.** The stamp is `mode=reused`, with `evidence=` the tree the tests ran
on, `evidence_mode`, and the evidence's `selection` and `target` lines; the event
is `source=reused`, with `evidence` and `delta` (the count of paths in between).

**The hook accepts a reused stamp exactly as a fresh one**, and has no rule of its
own for it: the branch, the base and the content rule bind the commit to the
stamp's `tree`, which is the tree the reuse ran its gates on.

**What is guaranteed mechanically:** the only difference between the tree the
tests passed on and the tree stamped lies in paths the default branch declared
inert; those paths are disjoint from code, tests, the harness, the hook,
`config.sh`, the policy files and the selector's files; the gates passed on the current tree; and no
run that started after the evidence was taken left it standing. **What rests on
the trust model:** that no test reads an inert path. A test can open
`docs/cli-reference.md`; that file is exactly what must never be declared inert,
and only the project can know it. So adoption is a procedure:

1. Declare only outputs: reports, run summaries, archived change folders.
2. Check the declaration once, in a scratch worktree: alter or delete the inert
   paths and run `verify --full`. The result must not change.
3. CI's full run stays the safety net. A CI failure on a head whose local evidence
   was reused counts as an escaped defect of the list.

Not in reuse, by design: CI's evidence (a reuse is local, of the stamp in this
worktree), any cache beyond the stamp, and any reading of which test depends on
which file.

**Cost.** A reuse decision is the identity (T0, T1), a handful of git calls on the
stamp and the difference, and the gates. Measured on a clone of norma's own checkout
on 2026-12-04, with `reports/**` declared inert: `--full` took 323 s, each of
five reuses about 0.8 s, and a refused reuse 0.5 s.

### `core/pre-commit` - the enforcement

**Not the default branch**, first: work belongs on a branch, and a phase-named one
where the project has phases. Then the stamp decides, and which rules apply
depends on which stamp there is:

| Stamp | Rule |
|---|---|
| none | refuse: nothing was verified |
| `.harness/stamp` present but unreadable, not `norma.stamp/2`, or without exactly one `branch`, `mode`, `base` and `tree` - or a `tree` that is not a tree | refuse. **Never falls back to file times**, even with a legacy stamp beside it |
| `.harness/stamp`, well formed | the evidence checks and the content rule below |
| no `.harness/stamp`, and a `.harness/verified` that is exactly one line of the 0.28.0 shape (`YYYY-MM-DD HH:MM:SS \| branch \| selection`) | the 0.28.0 rules - the stamp newer than every staged file, and no code against a docs-only stamp - and the hook says the stamp is not bound to content. **Compatibility, not a fallback**: only a 0.28.0 gate writes that shape, and the first v2 run removes it. It goes in the next minor version |
| a `.harness/verified` of any other shape (empty, more lines) | refuse |

**Evidence checks.** The stamp's `branch` must be the current branch - read by the
same `git symbolic-ref -q --short HEAD` the gate uses, `HEAD` when detached, so the
two cannot disagree. Its `base`, when not `-`, must be an ancestor of `HEAD`: a
stamp made on another branch, or against a history this branch no longer
contains, vouches for nothing here. A `base` of `-` is accepted only where the
checkout knows no default branch: with one, every run names a base, so a dash means
the stamp was written elsewhere - a `MERGE_HEAD` planted by hand and removed again -
and it vouches for no policy. The 0.28.0 hook recorded the branch and never
read it; these are new refusals, and the one they cost in practice is verifying on
`master` and then `git switch -c`, which is the order the loop already forbids.

**While a merge is being committed its `base` must be the authority it brings in.**
Ancestry is the wrong question there: the commit does not exist yet, `HEAD` is
still its first parent, and the policy that will govern it is on the side being
merged in. So with `MERGE_HEAD` present the hook computes the authority exactly as
the gate does - `merge-base(<default>, HEAD)`, `merge-base(<default>, MERGE_HEAD)`,
and whichever descends from the other - and refuses a stamp naming anything else,
old base included: "this merge brings in <B>'s policy". When the two share no
ancestor nothing can be named, so only the full-suite run is accepted, with no base
and recorded as `FULL merge_undetermined` - a docs-only stamp vouches for no test and
is refused. A checkout that knows no default branch has no authority to compare
against, so the ancestry rule above still applies there. A merge that brings in no
newer policy has both bases equal, so nothing changes for it, and no other commit
is affected: the rule is only read while `MERGE_HEAD` exists.

**Which merges this reaches.** A merge completed with `git commit` - its conflicts
resolved, or one started with `--no-commit` - goes through `pre-commit`, so the
rules above judge it. A merge that completes **without** conflict is a merge git
commits itself, and for that one git runs `pre-merge-commit` and never
`pre-commit`. So norma installs `.githooks/pre-merge-commit`, which **always
refuses**: the index already holds the merge result and no stamp names it yet. Git
leaves the merge in progress, the agent verifies the merged tree, and `git commit`
completes it through `pre-commit`, with `MERGE_HEAD` present - the rules above,
not a second copy of them written into the merge hook. `--no-verify` skips it as it
skips the other one, a fast-forward creates no commit and so never asks, and a
`pre-merge-commit` the project already had is **kept**, not replaced: the harness
writes this one only when the path is empty (#57).

**The content rule - verified content only.** C is `git write-tree` in the hook:
the tree about to be committed (under `git commit -a` or `commit <paths>` git
points the hook at the index it will commit, and `write-tree` yields exactly that
tree). P is `HEAD^{tree}`, or the empty tree for a root commit. **Every path that
differs between P and C must have the same entry - mode and blob, or absence - in
the stamped tree**, computed as the intersection of `git diff-tree -r --no-renames
--ignore-submodules=none --name-only P C` and the same between C and the stamped
tree. Both print a name with the same quoting, so names with spaces, quotes or
newlines compare as the same string. `--ignore-submodules=none` is pinned on every
diff the hook takes: a submodule set to `ignore = all` would otherwise make a moved
gitlink invisible to the content rule and to the docs-only rule alike. A mode
change, a symlink's target, a deletion and a file that became a directory are
entries like any other, each tested both ways.

What the commit brings is judged **relative to `HEAD`**, not to the commit an
amend replaces: an amend is checked on what is new against `HEAD`, so content a
commit took in without the hook (`--no-verify`, or a hook not yet installed) stays
in it through any later amend.

- Refused, because each puts a blob in C that was never verified: editing after
  verifying; hunk-level staging (`git add -p`) whose result was not the verified
  file; an amend that brings content new relative to `HEAD`.
- Accepted: **a commit holding some of the verified files and not others**, and a
  verified untracked file left out. The commit skill makes atomic commits from one
  verified change, and strict equality would make each of them re-run the gate.

What this vouches for, and the hook prints it whenever C is not the stamped tree:
**no content in the commit went unverified**. That is not the same as the
commit's whole tree having been verified as a combination - an intermediate commit
of an atomic series can hold a file without the one it needs. The pull request's
CI verifies the final head.

**A `docs-only` stamp may not cover code**, whatever the content rule says: a
verification-relevant path among the paths P→C is refused - the same set the
gate's `--docs-only` and `--changed` judge (see "The selector" above): a
`HARNESS_CODE_PATHS` prefix, `scripts/harness/**`, `.githooks/**`, or a
`HARNESS_FULL_PATHS` or `HARNESS_SELECT_PATHS` pattern. The hook never sources
`config.sh` for this: it extracts each list's literal one-line assignment with
`sed` - all three lists, `HARNESS_CODE_PATHS` included - from the working tree
and from the stamp's `base` commit together, and expands the patterns under
`set -f`. A branch that narrows its own code paths cannot then commit code under
a docs-only stamp. The content rule cannot catch this on its own - a
docs-only run with something staged judges only what is staged, while its tree
holds the whole working copy, so code edited before it would otherwise match.

The branch, base and content refusals print the command that would verify again -
the previous targets, ready to paste - because the agent that trips one has
usually lost track of what it verified. A git error computing any of the above
refuses.

The holes, said plainly: `git commit --no-verify`, which no git hook can close;
the git operations that run no pre-commit hook at all - `cherry-pick`, `rebase`,
and a `--no-verify` merge; a `pre-merge-commit` the project wrote itself or that
`norma upgrade` has not installed yet, which a conflict-free merge skips; and an
amend of a commit that entered by one of those, which is judged only on what is
new relative to `HEAD` and so keeps the unverified content it already had. CI
running the full suite on the pull request is the backstop, and the loop template
says so explicitly rather than pretending otherwise.

### `core/run` - the task's identity

Byte-identical in every project, and it encodes no stack-specific decision at
all: there is no config to source, because there is nothing here a project could
legitimately disagree with.

It exists because of one fact the rest of the harness had no way to express:
**a task run is not an agent session.** The loop deliberately splits a task
across sessions - the adversarial review asks for a fresh session on a different
model, a correction comes back afterwards, an unsupervised run fans out into
subagents - and before this, nothing tied those together. The verification stamp
describes one gate run. The change folder describes the artifacts. Neither says
"these four sessions were one task", which is exactly what somebody looking at
the telemetry those sessions emit needs to know.

```sh
scripts/harness/run start <change slug> [--kind production|benchmark]
scripts/harness/run status
scripts/harness/run event <type> [key=value...]
scripts/harness/run close [<output file>]
```

`start` writes `.harness/run.json`: a run id, the kind, the change, the branch,
the repository name, the timestamp and the norma version. No secrets, no prompts,
no model output, no absolute path from this machine - the summary it eventually
produces is committed, and a machine path in a committed file is a rule this
harness already has. `event` appends a line to `.harness/run-events.jsonl`.
`close` writes the summary - the run plus every event, verbatim - and removes
both files. It then says on stderr which rounds no review event is recorded as: with a
round 4 recorded and nothing below it, rounds 1-3, and any `round` that is not a number
from 1 to 999 is quoted as unreadable. That is a notice and nothing else: the exit
code and the summary are the same with it or without it, and it asks for no review,
verification or reopened run, only a mention in the pull request. The missing
rounds may be in the summary of a run closed earlier on the same branch, which
`close` cannot see and so only suggests.

Four decisions inside it, each one load-bearing:

- **A file in the worktree, not an environment variable.** The agent process is
  usually running before the task begins, and the independent reviewer is
  launched fresh and inherits nothing. An exported variable cannot describe a
  task that started after the shell did, which is the normal case rather than the
  edge one.
- **`.harness/`, which is already gitignored and already per worktree.** Two
  concurrent worktrees get separate contexts with no mechanism at all, because
  git gave each one its own working directory. Nothing had to be invented for
  concurrency, and the run id carries a random suffix only so two runs started in
  the same second are still distinct.
- **No run context is a normal state.** `event` is a silent no-op without one and
  exits 0. That is what lets the gate call it unconditionally, and what makes
  this whole feature invisible to a project that upgrades and never uses it.
- **It gates nothing.** A stale context - one started on another branch, or a
  week ago - is reported by `status` and by `doctor`, and marks the events it
  collects, but refuses nothing. Verification must not gain a way to fail that
  has nothing to do with the code, and `start` refusing a second branch is the
  one refusal, made at the only moment where it costs nobody a red gate.

The gate records its own result through it - mode, selection, outcome, exit code,
duration, and since 0.29.0 the `tree` and `base` its stamp names, plus a `reason`
(`identity`, `tree_changed`) when the run failed on the identity - and that record
is armed only once the gate is about to do real work, so the refusals above it
record nothing: no target named and no config are the harness being pointed at
the wrong thing, not a verification that happened. The record reaches no
network, and a `run` that is missing, broken or non-executable costs a record
and never a verification.

Three fields carry the duration, and a reader needs to know which one to believe:

| field | what it is |
| --- | --- |
| `duration_ms` | the measurement. Present whenever the machine offers a clock finer than a second, absent when it does not - never zero to stand in for a missing one. |
| `duration_clock` | where that measurement came from: `monotonic`, `realtime_ns` or `realtime_s`. |
| `duration_s` | whole seconds, truncated, kept at the type and meaning it has always had so consumers written before `duration_ms` existed do not change behaviour. **A new reader takes `duration_ms`**: a `0` here means "under a second", not "instant". |

`duration_s` is `duration_ms` divided by a thousand, in integers, so the two
never disagree. When the clock stepped backwards between the two reads - a wall
clock can, a monotonic one cannot - neither field is emitted, because an interval
that ran backwards did not measure a fast verification, it measured nothing.

The clock is probed once per verification, in this order, and the order is a
decision rather than a preference for the best clock:

| order | source | `duration_clock` |
| --- | --- | --- |
| 1 | `date +%s%N`, when the answer really carries nanoseconds | `realtime_ns` |
| 2 | `perl` + `Time::HiRes` CLOCK_MONOTONIC | `monotonic` |
| 3 | `date +%s` | `realtime_s` |

Monotonic is the better clock and it is second, because reaching it means
spawning an interpreter on every verification, and a `perl` that is present but
wedged hangs the gate with no portable way to bound it: `timeout` is not POSIX
and macOS does not ship it. Reproduced during review - a `perl` stub that sleeps
leaves `verify` running indefinitely on a Mac. Trying the command this script
already depends on first means the common machine never spawns perl at all, and
the clock step monotonic would have caught is refused below instead of being
measured wrong. A test asserts perl is not spawned when `date` answers; it is
the assertion that encodes this decision, and the only one that goes red if the
order is swapped back.

Being all digits is not enough to accept `date +%s%N`. **BusyBox does not
implement `%N` and drops it silently** - `date +%s%N` in alpine answers
`1789726082`, the same as `date +%s`, exit 0 - so the gate measures the answer
against `date +%s` and wants exactly nine more characters. Without that check it
would trim six characters off bare epoch seconds and publish `1789` as
milliseconds, and a two-second verification would record zero. Every Alpine
container in a CI would have reported that, quietly.

This is the defect that named the change: with only `date +%s`, every
verification shorter than a second recorded `duration_s=0`, and a zero produced
by truncation reads exactly like a zero somebody measured.

Two limits, both found by review and neither closed:

- **A wedged `perl` still hangs the gate** on a machine whose `date` cannot do
  nanoseconds, where perl is the only remaining precise source. `timeout` guards
  it where it exists. A gate that runs the project's own test command has the
  same exposure to that command, which is why this is a limit and not a refusal.
- **The nanosecond path assumes 64-bit shell arithmetic.** The reading itself is
  trimmed as a string rather than divided, so the 19-digit value never reaches
  `$(( ))`, but the subtraction of two millisecond counts is around 1.7×10¹² and
  a 32-bit shell would not hold it. Every platform this installs on today is
  64-bit; the day one is not, the symptom is a wrong duration rather than a
  failed verification.

### `core/land` - landing a green pull request

```sh
scripts/harness/land [--owner] <pr> [<owner>/<repo>#<pr>]
scripts/harness/land --landing [<pr>]
scripts/harness/land --review <pr> [tier=<t>] blocking=<n> unresolved=<n>
scripts/harness/land --tier <pr>
```

Waits for the pull request's CI, merges exactly the commit that went green, then
the companion pull request in another repository - the documentation site that
describes the change - and stops with nothing merged on red CI or a conflict.

Its exit status tells four outcomes apart (0.31.2, owner decision I-1): 0 merged -
or, run again, found its own verified merge already there; 1 a refusal with
nothing merged, or a stop whose message says what is merged - the first of two
when the companion does not merge, or a pull request already merged that this run
cannot accredit; 3 under mode B,
merged with a tree nobody verified, or whose tree could not be checked - never run
it again; 4 asked GitHub to merge and could not tell whether it did - read the
pull request's state before anything else, as the message says. 2 is a usage
error or a setting it does not take, before GitHub is asked anything. 1 is safe to
run again: `land` reads the pull request's state first and never merges a merged
one. On a run again, what a merge is held to is what `land` recorded on the pull
request when it made it - its acceptance under mode B - not the `config.sh` that
merge may have changed. Each case is in `docs/02-flows.md`.

It exists because, with several agents working at once, the slow part of a change
stopped being the CI and became the wait between a green check and somebody coming
back to press merge. A private repository on GitHub's free plan has no branch
protection and so no native auto-merge to hand that wait to; this is that, in the
same POSIX sh as the rest, with nothing to install but `gh`.

Who may run it is **not** decided here. It is the project's decision, recorded in
its own `docs/harness/mandatory-steps.md` as one line under `### Landing`,
`Landing: owner` or `Landing: agent`. What this file decides is how that line is
**read**, and `land --landing` is the only reader:

- **From the default branch as origin has it**, never from the working tree. The
  branch asking to be merged is the one place that cannot be trusted to say who
  may merge it: an agent that rewrote the line on its own branch would otherwise
  grant itself the merge. A branch that disagrees is told the default branch
  decides; no default branch known to git (`git remote set-head origin -a` fixes
  that) is `owner`.
- **The first non-blank line under the one `### Landing` heading**, and it must be
  exactly `Landing: agent` - a carriage return aside - to be `agent`. Anything
  else is `owner`: no section, two sections, another word or case, anything after
  the word, a `Landing:` line anywhere else in the document. It says on stderr
  when something was there but unreadable. Anchoring on the heading instead of
  tracking code fences is deliberate: the template quotes both values in its own
  prose, and a fence parser is one more thing to get wrong in the direction that
  merges.

An agent asks this instead of interpreting the document, because the moment it
reads the line is the moment it wants to merge, and every doubt has to fall on
the side nobody granted.

#### The change sets the bar, not its author

`Landing: agent` grants the merge to an agent; it does not grant every pull
request. Some are the owner's whatever the line says, because of what they change:

| what makes it the owner's | why |
|---|---|
| a file under `scripts/harness/`, `.githooks/`, `docs/harness/` or `.github/workflows/` - by its name or, for a rename, by its old one, in any case: on a case-insensitive checkout `.Githooks/pre-commit` is the hook | the gate, the hook, the loop and the CI that judges them. A change to any of them changes the bar the change itself is held to |
| in any directory - a monorepo package can carry its own: a file under `.agents/`, `.claude/`, `.codex/`, `.opencode/` or `.pi/`; `AGENTS.md`, `AGENTS.override.md`, `CLAUDE.md`, `CLAUDE.local.md` or `GEMINI.md`; a file under `.cursor/rules/`; `.mcp.json`, `opencode.json`, `opencode.jsonc`, `.cursor/mcp.json` or `.vscode/mcp.json`; and `.github/copilot-instructions.md` - matched the same way | what tells an agent what to do and what it may reach: its skills, its instructions, its settings, its hooks and its MCP servers. An agent that rewrites them rewrites the agent that lands next |
| a file matching `HARNESS_LAND_OWNER_PATHS` in `config.sh` - read from the default branch, in GitHub's path syntax, no `!` | what this project considers too sensitive to land unattended - migrations, payments, authentication. It adds to the list above and cannot remove from it |
| `verify --floor` reporting findings, or unable to check | a skip, a suppression, a deleted test, assertions removed, `config.sh` touched: the cheapest roads to green. Measured on 2026-10-07, three of 28 merged pull requests in three consumers would have gone to the owner, every one with something real to look at |
| a file list, a file count, a head or a floor that cannot be read; more than the 3000 files GitHub lists; a head that moved while its files were read | a doubt, and every doubt falls on the side nobody granted |
| a comment or a review from the repository's own people whose first line starts `Owner review`, whatever its verdict; comments or reviews that cannot be read | the owner stepping in by hand, the way they already did. A comment can take the merge away from an agent, never grant one - see below |
| a companion touching the harness's own paths | its repository's list and floor cannot be read from here, but a workflow lands in a documentation site too. `land` refuses both before either merges |

`land --landing <pr>` prints `owner` for such a pull request, with the reason on
stderr, and `land <pr>` refuses it with nothing merged and the command the owner
lands it with: `land --owner <pr> [companion]`. Under `Landing: owner` none of this
runs - every landing is already the owner's - and `--landing <pr>` answers without
asking GitHub.

`HARNESS_LAND_FIXED_PATHS=agent` in `config.sh`, read from the default branch,
hands the first two rows to the agent, but for `scripts/harness/` and
`.github/workflows/`: the owner's standing word, for one project, that an agent
lands a pull request touching the loop, the hook or the agents' files too. Those
two directories, `HARNESS_LAND_OWNER_PATHS`, the floor guard, every doubt and the
companion's rule still hold. `all` hands `.github/workflows/` over as well: the
owner accepting, for one project, that the CI a branch is judged by is the
branch's own. Unset, nothing changes; any other value refuses.

A **norma upgrade** is not the owner's for touching `scripts/harness/`, under any
of the three. When every file the pull request touches there - by its name or its
old one, in any case - is `verify`, `run`, `land` or `VERSION`, and each is, at the
head, byte for byte the copy in the norma installed on the machine running `land`
(`norma home`), the change sets no bar of its own: it is the release the owner
already installed. A deleted, renamed or edited file, `config.sh`, a head whose
`scripts/harness/VERSION` is not that norma's, a default branch already stamped
newer - a downgrade, byte for byte an older and weaker gate, when the machine's
norma is behind the project's - no `norma` on the machine, or a checkout
elsewhere keeps `scripts/harness/` the owner's. The
floor guard and every other row still apply. This is what used to leave every
upgrade pull request for the owner to merge by hand.

Decisions inside it:

- **In `land` too, not only in `--landing`.** The template that tells an agent to
  ask is the project's after the first write, so a consumer installed before this
  keeps telling its agents to run `--landing` with no pull request. The refusal in
  `land` is the part that arrives with `norma upgrade` whatever the project's
  documents say.
- **`--owner` is a flag, not a proof.** `land` cannot tell who runs it. The flag
  makes landing such a pull request a deliberate, visible act - in the command, in
  the shell history, in the agent's transcript - and the skills forbid an agent to
  pass it unless the owner said so for that pull request. It is the same trust
  `Landing: agent` already rests on, made explicit at the one point that matters.
- **The floor is read from the checkout, so the checkout must be the pull
  request.** `verify --floor` reads the working tree against its merge base; `land`
  runs it only when `HEAD` is the pull request's head, which is the case for an
  agent landing the branch it just pushed, and answers `owner` otherwise rather
  than judge other code. A checkout with untracked files can report findings the
  pull request does not have; that errs towards the owner too.
- **The floor guard of the branch is trusted only because the harness's own paths
  are checked first.** A branch that rewrote `scripts/harness/verify` to say clean,
  or `config.sh` to narrow `HARNESS_CODE_PATHS`, is already the owner's for
  touching them.
- **The fixed list can be handed over, whole, by the owner.** Measured on
  2026-10-28, 18 of intriga's last 20 merged pull requests were the owner's, 12 of
  them for one status line in `AGENTS.md`: the owner was saying "merge" to every
  one, a review point in name only. A path cannot tell a status line from an
  instruction, so the setting does not try: it hands over the fixed list, not a
  part of it chosen file by file. It keeps back the two directories whose change
  could make the pull request itself pass: `scripts/harness/`, because the floor
  guard `land` runs is the branch's own `scripts/harness/verify`, and
  `.github/workflows/`, because the CI `land` waits for runs the branch's own
  workflow - `run: true` in place of the tests goes green, and the floor guard
  does not read workflows. That also keeps `config.sh` - so turning the setting
  on, or off, is the owner's to land - a `norma upgrade`, and a Dependabot bump
  of an action. What it hands over still changes the next agent's instructions;
  the owner who sets it accepts that.
- **Read at the pinned head, and the head may only move by `land`'s own update.**
  The check runs after both heads are pinned and before anything merges; the head
  is read again after it, and a head that moved refuses. A pull request brought up
  to date during the wait is not checked again - the update merges the base, whose
  files are not the change's - but its new head must have the checked head as its
  first parent, or it is a push nobody checked and `land` refuses.

#### The owner's word, on one pull request

The owner and the agents usually write with one GitHub account, so the owner
cannot use GitHub's "Request changes" - nobody can on their own pull request - and
a comment's author says nothing about who wrote it. The owner already had a habit
that does: a top-level comment whose first line reads `**Owner review — VERDICT
...**`. Under `Landing: agent`, a comment or a review body whose first line that
is not blank starts `Owner review` makes the pull request the
owner's: `--landing <pr>` prints `owner`, and `land` refuses it with nothing
merged and the `--owner` command. What it guarantees, and where it stops:

- **Any verdict holds, and only `--owner` releases it.** `ACCEPT` included: a
  comment can take a merge away from an agent, never grant one. An owner who has
  read it and wants it merged lands it, or tells the agent to for that pull
  request - which is what `--owner` already means.
- **The first line, from the repository's people.** Blank lines are skipped, and
  so is whatever precedes the first letter or digit - bold, a heading, a bullet,
  a quote mark, an invisible space - and the case is ignored, because a typo must
  not let an agent merge what the owner held. A `Re:`, a mention further down or
  an agent's own header about the owner's review holds nothing - measured on
  2026-11-17 against the eleven first lines mentioning the owner on sixteen of the
  consumers' pull requests, the owner's three matched and the agents' eight did
  not. Only `OWNER`, `MEMBER` and `COLLABORATOR` count, so a stranger on a
  public repository cannot stop a merge. Inline review comments are not read: they
  are about a line, not about the merge.
- **Every page.** Comments and reviews are read with `--paginate`, a hundred at a
  time; a pull request is never judged on its first page.
- **A read that fails is the owner's.** Comments or reviews that cannot be read -
  a network error, a 5xx, a rate limit - refuse with nothing merged and say
  which: nobody can say what was on them.
- **Read before the wait and again right before each merge.** One posted while CI
  ran, or while `land` brought the branch up to date, stops the merge. One posted
  in the seconds between the last read and `gh pr merge` is not seen: GitHub has
  nothing to pin a merge to a set of comments, as `--match-head-commit` pins it to
  a head. The window is two API calls long.
- **Comments as they are now.** An Owner review edited so its first line no
  longer starts that way, or deleted, no longer holds - and with one account an
  agent could do either. `land` cannot tell, and reading the edit history would be
  a second reader and a rule about which version counts. What stands in the way is
  a rule, not a check: the skills forbid an agent to begin a comment with `Owner
  review` or to edit or delete a comment it did not write, and have it open every
  comment it posts with a line saying an agent wrote it. An agent that breaks the
  rule gets past the hold, as one passing `--owner` would.
- **The main pull request only, under `Landing: agent` only.** The companion's
  comments are not read; it is held to its own repository's process, as for the
  review verdict. Under `Landing: owner`, and with `--owner`, every landing is
  already the owner's, and nothing is read.

#### A review's verdict, on one commit

The adversarial review ends in a report and a run event, and neither is something
a merge can check: the report is prose in a pull request, and the event lives in
the gitignored `.harness/` of whichever machine ran it, until `run close` removes
it. `land --review <pr> blocking=<n> unresolved=<n>` turns the verdict into the
commit status `norma/review` on the pull request's head - `success` only with
nothing blocking and nothing unresolved, `failure` otherwise, the counts in its
description - and `HARNESS_LAND_REVIEW=required` in `config.sh`, read from the
default branch, makes a passing one a condition of the merge.

- **A status, not a marker in the pull request.** GitHub attaches it to one
  commit, so a push leaves the new head with no verdict at all, which is exactly
  "an approval covers one commit". It shows with the checks, and the CI reviewer
  that may one day post it uses the same mechanism.
- **Only from a checkout at that head, with no change to a tracked file.** The
  verdict is posted for the commit checked out. The review itself runs before the
  commit exists, so this proves the commit is clean, not that the review read it:
  the loop asks for a new review of any diff pushed after it. Untracked files are
  not read - a worktree always has logs and screenshots that are not the change.
- **Required in both modes, and `--owner` does not stand in for it.** A project
  that turns it on gets a review before every merge, whoever runs `land`. An owner
  who read the pull request posts the verdict the same way.
- **Asked before the wait.** CI on a head nobody reviewed is time spent on a merge
  that will not happen.
- **`land`'s own update keeps it.** A head brought up to date with its base is a
  new commit with no status. It is accepted when it is a merge whose first parent
  is the reviewed head and whose second is already on the base - the same rule
  that keeps a checked head - and refused otherwise: a commit on top, or a merge
  of anything else, is a push nobody judged. What it cannot see is an edit made
  inside such a merge in the seconds between the update and the read.
- **A failing verdict is a red status.** Without the setting, `land` refuses it
  as it refuses any red check while it waits for CI - and so a pull request with
  no CI to wait for, one inside `HARNESS_LAND_NO_CI`, is not stopped by it. With
  the setting it is read before the wait, CI or not.
- **The main pull request only.** A companion in another repository is held to
  its own process; `land` asks it nothing but the harness's paths under
  `Landing: agent`.
- **A self-reported verdict, not a proof.** Whoever can push can post it, and in
  a one-person project the author, the reviewer and the account are the same, so
  no check on who posted it would hold. `land` cannot tell that a review ran; the
  skills forbid posting counts no review produced. What makes it a record is that
  it is tied to one commit and visible on it; what would make it independent is a
  CI job the author does not run posting it instead.

- **The CI in the list is GitHub Actions', and the agents are named ones** -
  Claude Code, Codex, opencode, pi, Gemini, Cursor, Copilot and the editors' MCP
  files. CI configured elsewhere - `.gitlab-ci.yml`, `Jenkinsfile`, `.circleci/` -
  and any other agent's files are the project's to add to
  `HARNESS_LAND_OWNER_PATHS`; `harness-setup` asks.

The decisions inside it:

- **Its settings come from the default branch too.** `HARNESS_LAND_NO_CI` and
  `HARNESS_LAND_METHOD` are read from `scripts/harness/config.sh` as origin's
  default branch has it, for the reason the Landing line is: read from the working
  tree, a branch could set `HARNESS_LAND_NO_CI="**"` and merge itself without
  waiting for its CI. A change to either takes effect once it is on the default
  branch, and as fresh as the last fetch. With no default branch known to git, or
  no `config.sh` on it, `land` says so and uses the defaults - wait for CI, merge -
  which is the reading that can only wait longer, never merge sooner.
- **`--match-head-commit` with the sha read before the wait**, for the pull
  request and for its companion. A push after that point would otherwise land a
  commit no check ran on. GitHub refuses the merge instead, and `land` says so; a
  head it cannot read refuses before anything, rather than merging unpinned.
- **Mergeability is checked before CI.** GitHub runs no `pull_request` workflow on
  a conflicting pull request, so waiting for its checks would wait for nothing.
- **No checks is not green.** A pull request that never gets a check refuses -
  unless every file it touches matches `HARNESS_LAND_NO_CI` in `config.sh`, the
  project's copy of its own `paths-ignore`. The list lives with the project
  because the CI workflow is the project's, and an unset list is the safe
  reading: everything waits. The patterns are read **in GitHub's syntax**, not the
  shell's - `**` crosses a directory, `*` and `?` do not - because read the
  shell's way `*.md` would skip the wait for a `src/README.md` GitHub does run CI
  for. A `!` negation is refused rather than half-honoured, and so *(0.31.2, A5)*
  is a `[...]` class GitHub would read - `**.[mM][dD]` is written out as
  `**.md **.MD` and the like. The file list comes
  from the paginated API, and a list that cannot be read refuses, as does a
  pattern the translation cannot turn into a valid expression: silence or an
  error is never "nothing CI runs on". A rename counts by **both of its names** -
  the API lists the old one as `previous_filename` - so moving a file out of a
  path CI runs on still waits for it, as a rename does for the owner's paths. A
  pull request on which no check appears
  in the two minutes `land` waits for the first one is told apart from red CI:
  it says no checks appeared and names `HARNESS_LAND_NO_CI`, because "CI is not
  green" sent agents looking for a failure on a documentation pull request
  whose checks were never coming.
- **Green twice, and green by its buckets.** `gh pr checks --watch` sees the
  checks that exist when it starts, and a slower workflow can register its own
  after a fast one went green. So after the watch passes, `land` looks again
  thirty seconds later and watches again if something new is pending. Thirty
  seconds is a grace period, not a guarantee: a workflow that registers later
  than that is still missed. **The exit statuses are not the answer.** `gh` counts
  a check that was `cancelled` - which is how the Actions job a workflow's
  `timeout-minutes` killed is reported - as neither a failure nor a success, so a
  pull request whose only job ran out of time left the watch and the re-check
  both exiting 0 with nothing that passed; that is issue #37, and it merged a
  pull request. So once both are green, `land` reads the checks themselves -
  `gh pr checks <pr> -R <repo> --json name,bucket`, and `state` and `workflow`
  too for the required checks below - and refuses, naming them, on
  any bucket that is neither `pass` nor `skipping`. **`skipping` counts as
  passing** for a check `HARNESS_LAND_REQUIRED_CHECKS` does not name (below):
  GitHub itself treats a skipped required check as satisfied, so a
  workflow that skips a job by design is not a red one. `neutral` falls in that
  same bucket - `gh` files a check with a `neutral` conclusion under `skipping` -
  so it counts as green, as it does for GitHub itself. `fail` and `cancel` stop
  the merge, `pending` is what the loop above is for, and a read that fails, an
  answer `jq` cannot parse or a list that comes back empty refuses: an exit
  status with no readable answer behind it is not green either, and neither is
  an empty list. The cost is a version: `--json` on `gh pr checks` arrived
  in gh 2.50.0, so `land` needs that or newer - below it it refuses at the start
  of the merge path, before the wait and before any write, and nothing merges.
- **Green names its checks** (0.31.0). Green is only as good as the checks that
  ran: a repository that switches its code workflow off on the server keeps the
  others - a planning check, the `norma/review` status - and they end green over
  code nothing built. That is how two pull requests that each verified alone, on
  the same base, broke a consumer's default branch together: neither was behind
  (no strict rule), and nothing compiled the pair. `HARNESS_LAND_REQUIRED_CHECKS`
  on the default branch's `config.sh` makes each check it names a condition: once
  the rest is green, every named check must have **passed**, or `land` refuses
  naming each one and why. Unset, green is what it was. `norma doctor` warns while
  a repository waits for CI with the list unset; one with no CI lands on local
  evidence (mode B) instead.
  - **Skipped is not passed** (0.31.1). A required job its own condition turned
    off - a path filter that misjudged, a `needs` whose parent was cancelled, a
    branch that edits the workflow - built nothing, so green over it is the same
    hole the list closes. Until 0.31.1 a required check in `skipping` was
    satisfied. `HARNESS_LAND_SKIPPABLE_CHECKS` names the required checks that may
    end skipped instead, by the default branch's word; a check listed there must
    still have run to that end, because one that never appeared is not a skip.
    An entry there that is not required has no effect.
  - **Neutral is never a pass.** `gh` files a `neutral` conclusion in the same
    bucket as a skip, and its `state` tells them apart: a required check is read
    from both, so a skip and a neutral are refused and named for what they are.
    A check that ends neutral by design is conditional, not required.
  - **Entries.** One per line, or separated by commas outside parentheses: a
    matrix job, `test (ubuntu-latest, 20)`, is one name, and a list written for
    0.31.0, `lint, test`, reads as it did. So a check whose name holds a comma
    outside parentheses cannot be required: it is read as several entries, each
    required on its own - a line is split at its commas too - so the list cannot
    say what was meant. Rename such a job, or keep its comma inside parentheses.
    Names are matched exactly: a reusable workflow's job, `build / test`, is one
    name too. An entry names a check, not
    the one check: where several share the name - two workflows, or a job and a
    commit status - one that passed satisfies it, whatever the others ended as
    short of failing, which stops the merge before any entry is read.
  - **`<workflow> :: <job>` binds a check to the Actions workflow that ran it.**
    Not the `/` GitHub shows between them: that is already in the names of a
    reusable workflow's jobs.
    A commit status has no workflow, so one posted with the job's name - as any
    token can post `norma/review` - does not stand in for it, and two workflows
    with a job of the same name are told apart. **It is partial**: a workflow is
    a name, not a path or a hash, and a pull request that adds a workflow of that
    name satisfies it. It does not replace keeping `.github/workflows/` the
    owner's. Without it, a check is matched by name alone. Bound, an entry is
    satisfied the same way within its workflow: a run of another event that was
    skipped does not undo one that passed.
  - **` :: ` is reserved by this syntax.** An entry that still holds it once its
    ends are trimmed is read as bound, split at the first one: a check whose own
    name holds ` :: ` cannot be required, and a workflow whose name holds one
    cannot be bound.
- **The companion goes second, and only after the first merged.** Documentation
  describing code that was never merged is worse than documentation that lags a
  minute. A companion that conflicts stops `land` with the first one merged and
  says exactly that. The companion is pinned but **not CI-gated**: it is the
  documentation that goes with the change, and the repositories that hold it
  often run no CI at all, where "no checks is not green" would refuse every one.
- **The companion merges the way its own repository takes.** `HARNESS_LAND_METHOD`
  is this project's decision about this project's repository; the companion's
  repository has its own, and a documentation site that keeps a linear history
  refuses a merge commit. So before anything merges, `land` reads which methods
  the companion's repository allows and which the rules on its base leave - a
  linear history removes `merge`, a ruleset's allowed methods narrow the rest -
  and takes `HARNESS_LAND_METHOD` if it is among them, otherwise the first of
  squash, rebase and merge that is. None left, or a repository it cannot read,
  refuses with nothing merged. Rules that cannot be read count as none: a private
  repository on the free plan answers 403 because it has none, and if that
  reading is wrong the companion's merge is refused, no worse than not asking.
  Classic branch protection is not read - it needs admin rights to read - and
  neither is a merge queue's method, so either is still found only at the merge.
  The method is said when it is not the project's.
- **The token of the gh account named like the repository's owner**, when there
  is one and neither `GH_TOKEN` nor `GITHUB_TOKEN` was given. A machine with a
  work and a personal account otherwise asks GitHub as the wrong one and gets a
  404. The same token serves the companion, so a companion under another owner
  fails at its first check, before anything merges.

- **The branch goes last, after what was stacked on it has moved.** GitHub
  closes - does not retarget - an open pull request whose base branch is deleted,
  and a closed one cannot be reopened until the branch is pushed back; this
  happened on a stack of four. So `land` merges without `--delete-branch`, moves
  every open pull request based on the merged branch onto that pull request's
  base, and only then deletes the branch. One it cannot move, or not knowing
  which depend on it, keeps the branch and says so. A repository that deletes
  merged branches itself has already done it, and has retargeted the stacked pull
  requests too, racing `land`'s own move: a move that fails counts as done when
  the pull request already points at the base, and only then. A failed delete is
  reported only when the branch is really still there.
- **The REST API where `gh`'s own commands vary by version.** `gh pr
  update-branch` does not exist in the `gh` Ubuntu ships (2.46), and `gh pr edit`
  there fails on a deprecated GraphQL field even when the edit went through - found
  landing norma's own pull requests on 2026-10-21, when the first stopped a stacked
  pull request from landing and the second reported a branch kept that GitHub had
  already deleted. `land` updates a branch with `PUT .../update-branch`, passing
  the pinned head as `expected_head_sha`, and moves a stacked pull request with
  `PATCH .../pulls/<n>`.
- **A pull request behind its base is brought up to date, not refused.** A
  repository that merges only up-to-date branches refuses one whose base moved -
  before the wait, or during it, when another pull request lands first, which with
  several agents is the normal case. `land` asks GitHub's REST API to update it
  from the pinned head, and the update is a new head: pinned and waited for like
  the first. **Unless there is no check to wait for.** An update makes a new head,
  and the only thing that verifies a new head is CI; a pull request every file of
  which is on `HARNESS_LAND_NO_CI` paths has none, so the update would merge the
  base's commits combined with the branch's - a tree neither side's checks ran on.
  `land` refuses before making it, and whoever runs it brings the branch up to
  date locally, verifies that tree and pushes it. Three updates and it
  stops - the base is moving faster than CI. It waits for the update commit to
  become the reported head before pinning it, so the pin never names the old one.
  Any other refused merge says only that GitHub refused it, with GitHub's own
  message above, rather than guessing why. An error from `gh` is a refusal only
  once GitHub says the pull request is still open: a timeout can come after the
  merge landed, so one merged at the pinned head is this merge, and one whose state
  cannot be read is exit 4, never merged again. Two limits: the companion
  is not brought up to date - in a repository that requires it, a moved base
  stops `land` with the first pull request merged, saying so; and an update made
  with a token that GitHub does not let start workflows (`GITHUB_TOKEN`, a bot)
  gets no CI, which ends in "no checks appeared" after the discovery wait -
  closed, but slow.

What it does not do: resolve a conflict, retry a red check, or decide anything a
human or the loop should. Those belong to whoever runs it. And one limit it
cannot close: a pull request's CI tests the merge with the base as it was, and
`--match-head-commit` pins the head, not the base - if the base branch moves
during the wait, the merged result is one no check ran on. The CI on the base
branch after the merge is the backstop for that, as it is for any merge.
Measured on 2026-11-17 over 316 merged pull requests on the consumers: the base
moved during the wait in 20, touching files the pull request also touched in 14,
and none left the base branch red. A second CI run on every landing would pay for
a case that has not happened.

#### Review tiers and convergence

An opt-in, decided in [`proposals/0.29.0-adaptive-verification.md`](proposals/0.29.0-adaptive-verification.md)
section 3. With `HARNESS_REVIEW_TIERS` unset, `land` behaves exactly as in 0.28.0;
a `tier=` given to `--review` is accepted and not recorded.

Seven concepts, seven owners:

| Concept | Decided by | Mechanical? |
|---|---|---|
| Minimum tier | `land`, from the change's files + trusted config + floor | yes |
| Review method | `adversarial-review`, scaled by tier | no - instructions |
| Verdict | `norma/review` status: tier, round, blocking, unresolved | posted by `land --review`; the counts are self-reported |
| Identity of the reviewed code | the status lives on one sha; `--review` needs a clean checkout at it | yes |
| Convergence | count of failing `norma/review` statuses on the PR's commits | derived, with stated limits |
| Human intervention | owner paths, floor, "Owner review" comment, non-convergence | yes |
| Authorization to merge | `Landing:` line + `--owner` | yes (unchanged) |

**Configuration**, in `config.sh`, read from the default branch as every `land`
setting is:

```sh
HARNESS_REVIEW_TIERS=on          # opt-in; any other value refuses
HARNESS_REVIEW_DEEP_PATHS="..."  # the default branch's ∪ the pull request's own
HARNESS_REVIEW_QUICK_PATHS="..." # the default branch's only
HARNESS_REVIEW_MAX_ROUNDS=3      # the default branch's only; integer >= 1, 3 when unset
```

`TIERS=on` implies `HARNESS_LAND_REVIEW=required`: a tier with no review to check
it means nothing. A list that raises the bar is read from the default branch and
from the pull request together; one that lowers it, from the default branch
alone. The pull request's lists - `HARNESS_REVIEW_DEEP_PATHS`, and
`HARNESS_CODE_PATHS`, `HARNESS_FULL_PATHS` and `HARNESS_SELECT_PATHS` for the
quick rule - are read from its `config.sh` at the head as literal assignments,
with `sed`, from the commit when git has it and from GitHub otherwise. **The pull
request's `config.sh` is never run in `land`'s shell**: a list it builds any other
way is not seen, which can only leave the bar where the default branch sets it.
Every list is matched with globbing off and in GitHub's syntax; the lists that
raise the bar in any case, as the owner paths are, and `HARNESS_REVIEW_QUICK_PATHS`,
the one that lowers it, only in the case it is written in. A pattern that cannot
be read - one holding `[` or `]` among them *(0.31.2, A5)* - is a doubt, and every
doubt is deep.

**The minimum tier** of a pull request, from its files by name and by previous
name:

- **deep** if any file matches `HARNESS_REVIEW_DEEP_PATHS`; or the effective
  owner paths - `HARNESS_LAND_OWNER_PATHS` plus the fixed paths
  `HARNESS_LAND_FIXED_PATHS` leaves to the owner; or a verification mechanism -
  `scripts/harness/**` (except a norma upgrade identical to the norma installed
  here), `.githooks/**`, `.github/workflows/**`, `HARNESS_SELECT_PATHS`; or the
  floor guard, run by `land --review` on the head checkout it already requires,
  finds the bar lowered or cannot check. Under `HARNESS_LAND_FIXED_PATHS=all` the
  workflows are the agent's to land and still deep to review: deep does not imply
  human. A file list, a file count or a `config.sh` that cannot be read, or more
  files than GitHub lists, is deep.
- **quick** if no file is in the verification-relevant set - `HARNESS_CODE_PATHS`,
  `HARNESS_FULL_PATHS`, `HARNESS_SELECT_PATHS`, `scripts/harness/`, `.githooks/` -
  or every file matches `HARNESS_REVIEW_QUICK_PATHS`; and no file is an agent
  instruction, which changes what agents do. That is every path the harness keeps
  for the owner (the table under "The change sets the bar, not its author":
  `AGENTS.md`, `CLAUDE.md`, `.agents/**`, `.claude/**`, MCP servers and the other
  agents' files, in any directory, and `docs/harness/**`) plus `REVIEW.md`,
  whatever `HARNESS_LAND_FIXED_PATHS` hands to the agent to land. The design
  record lists six of them; the harness's own list of agents' files is the longer
  one, and an MCP server changes what an agent may reach as much as `CLAUDE.md`.
- **standard** otherwise. The agent may review at a higher tier, never a lower one.

`land --tier <pr>` prints the minimum on stdout and the reasons on stderr. From a
checkout at the head it judges the floor too; from anywhere else it says the floor
was not judged, which can only raise the minimum, to deep, at `--review`.
`land --tier` with no pull request computes the same minimum for the change in this
checkout - committed or not - reading its files from `verify --files` and its
`config.sh` from the working tree as text, and judging the floor here; it asks
GitHub nothing, and never counts `scripts/harness/` as a norma upgrade, so such a
change is deep there. It is what `run brief` puts in the review brief.

**`land --review <pr> tier=<t> blocking=<n> unresolved=<n>`**, with tiers on:

1. `tier` is required, and must be at least the minimum. A lower one refuses with
   nothing posted, naming the files and the reasons.
2. **The round is derived, not declared.** F = the failing `norma/review` postings
   on the pull request's commits (`pulls/<n>/commits`, then the full status list
   of each commit, which keeps overwritten postings). The posting being made is
   round F + 1.
3. **Escalation when the budget is spent with blockers.** A failing posting at
   round ≥ `HARNESS_REVIEW_MAX_ROUNDS` makes F ≥ MAX, and that alone makes the
   pull request the owner's to land. No extra round is demanded first and no
   separate mark is stored; `--review` prints the escalation when it posts that
   failure. A success at any round ≤ MAX escalates nothing.
4. The status description is `tier=<t> min=<m> round=<r>/<max> blocking=<b> unresolved=<u>`,
   `min` the minimum computed at `--review`, floor included. `round` is F + 1
   (item 2): passing verdicts are not counted, and the budget is spent by failing
   ones - `failure` or `error` - alone. Rounds that cannot be
   counted are posted as `round=unknown/<max>`, and `--review` says the pull
   request is the owner's.

**At the merge**, with tiers on:

- There must be a `success` on the head whose `tier` is at least both its
  recorded `min` and the minimum recomputed from the paths. A verdict with no
  tier or minimum refuses.
- The floor is judged once, at `--review`, where the head is checked out. At the
  merge it is not recomputed, so it does not depend on where `land` runs. The
  norma-upgrade exception does: it needs the checkout at the head and the norma
  installed here, and without them `scripts/harness/` counts as deep - the
  conservative side. When the exception lowered the minimum, `--tier` and
  `--review` say so, and that a verdict below deep is then refused by a merge run
  anywhere else; `tier=deep` avoids that.
- Under `Landing: agent`, F ≥ MAX on the pull request's commits makes it the
  owner's to land - "did not converge" - and so do rounds that cannot be counted.
  `--landing <pr>` answers the same. Under `Landing: owner`, and with `--owner`,
  the owner is already the one landing.

**Limits, as they are:**

- **A status is forgeable.** Anyone who can post statuses - the agent's own `gh`
  token included - can post `norma/review` without `land`. What `land` checks is
  the description's shape and tier, not who posted it. Independence needs a poster
  the author does not control (a CI job) - out of scope.
- **Counts are self-reported**, as in 0.28.0.
- **The round count is a lower bound.** A round that never posted a verdict is not
  counted, and a review can iterate locally without posting. What is counted
  cannot be erased: statuses cannot be deleted.
- **A force push removes old commits from the pull request's list**, and their
  failures are then invisible. A `head_ref_force_pushed` event in its timeline,
  more than 250 commits, or an API error makes the rounds **unknown**, and the
  pull request the owner's. `land`'s own updates are merges, so the loop never
  needs a force push.
- **A changed base can bring in another pull request's history.** A stacked pull
  request whose parent was squash-merged keeps the parent's commits, and their
  failing verdicts would count as its own rounds. A `base_ref_changed` event in
  its timeline makes the rounds **unknown** too, and the pull request the owner's:
  an incomplete history is the owner's to judge.
- **The rounds are counted twice under `Landing: agent`**: before CI is waited
  for, and again right before the merge, so a failing round posted while CI ran
  that spends the budget stops the agent's merge. What is posted in the seconds
  between that count and the merge is not seen.

### `profiles/*.sh` - stack adapters

Sixteen prefab `config.sh` files: `django`, `dotnet`, `elixir`, `flutter`, `go`,
`gradle`, `java-maven`, `laravel`, `next`, `node`, `pnpm-turbo`, `python`, `ruby`,
`rust`, `swift`, `terraform`.

Detection walks the manifests most specific first - a file only one stack ever
writes (`mix.exs`, `Package.swift`, `pom.xml`, `artisan`) before one several share
(`package.json`) - and `--profile` wins, which is what a repository carrying two
manifests needs: a Tauri app, a .NET service with a JS frontend. Two tests keep
this honest: every name detection can emit must have a profile file behind it,
and every profile must be valid sh satisfying the contract the gate checks at
startup - otherwise `install` hands a project a config that refuses to run.

**What a profile is not: tested support.** The commands inside were never run
against a real toolchain of that stack, and this repository has no way to run
them. What is verified is the shape, not the behaviour. A profile is therefore a
draft of the project's own `config.sh`, and the project owns it from the first
write.

The interesting content of a profile is often its comments, because they carry
what the contract cannot express: that `cargo test`, `dotnet test`, Gradle and
`swift test` filter by test *name* rather than by path, so a named selection is a
filter and the report has to say what it actually selected; that Android's task is
`testDebugUnitTest`; that Django's runner takes dotted labels; that Go code at the
repository root has to be named as a file in `HARNESS_CODE_PATHS`, because a
directory entry cannot reach it; that a Terraform plan against a real workspace needs
credentials and therefore belongs in runtime verification rather than in a gate. Each also
sets `HARNESS_FULL_PATHS` for its stack - the lockfiles, manifests, toolchain pins
and runner configuration a selection cannot see past. Until 0.31.1 that list was a
commented suggestion, so a new project treated a dependency bump outside the code
paths as documentation: `--docs-only`, the selector and a reuse across a moved base
all let it through without tests. The list is a start, not a complete one: a
fixture, a schema or a template a test reads outside `HARNESS_CODE_PATHS` is the
project's to add. A project installed earlier keeps its `config.sh` as it is -
`upgrade` never writes it - and `norma doctor` warns while the list is unset,
quoting the detected profile's. Where its runner passes a target that matches no
test (`cargo test`, `go test -run`, `dotnet test --filter`, `swift test
--filter`, RSpec), a profile says so, because under a selector that turns a wrong
target into a silent pass. A profile
is a starting point, not a constraint: it lands as the project's own file and is
never overwritten.

### `skills/` - the canonical library

See [`03-skills.md`](03-skills.md).

### `templates/` - the documents a project inherits and then owns

`agents-section.md` (the block injected into `AGENTS.md`), `mandatory-steps.md`
(the loop), `architecture-rules.md` (the adoption map over the shared
architectural reference), `openspec-config.yaml`.

**Who merges is the project's, in one line of its loop.** `mandatory-steps.md`
carries `Landing: owner` or `Landing: agent` in step 9: whether the agent that
opened a pull request lands it with `scripts/harness/land`, or leaves the merge to
the owner. It is a decision, so it lives in the file the project owns; it is one
line rather than prose, so a skill can read it without interpreting a paragraph.
The template ships `owner`, the answer that changes nothing for a project that
never thinks about it. The `AGENTS.md` block, which every upgrade refreshes, reads
a loop with no such line - every project installed before it existed - as
`owner` too, so an upgrade never hands an agent a merge nobody granted.

## Decisions, and why - do not undo these without reading the reason

**Vendored, not symlinked.** Skills are copied into `.agents/skills/<name>/` as
real directories. A symlink into `$HOME` looks tidier and is a trap: it gets
committed, and then it does not resolve on another machine or in CI. This was a
real bug in a consumer repository before the copy rule existed. `doctor` fails on
any symlink that escapes the repository. The cost is that improvements need
`harness upgrade`, which is what `VERSION` is for.

**One skill is deliberately not vendored.** `start-project` runs before the
repository exists, so there is nowhere to vendor it to; it is reached through
`$(norma home)/skills/start-project/SKILL.md`. Adding it to `VENDORED_SKILLS`
would ship the founding interview into every project that has already been
founded. The test suite asserts its absence from an install, so the omission
cannot be silently "fixed".

**A generic gate that sources a config, rather than a generated gate.** The three
consumer repositories had hand-written gates differing in exactly four values.
Generating a file per project would have re-created the same drift with extra
machinery.

**The project owns its `AGENTS.md` harness section - unless it keeps the
markers.** The installer writes the block only when the file does not exist or
says nothing about the harness. All three consumers had customised that section
within days; owning the whole file would have overwritten real content on the
first upgrade.

The markers are what resolves that. `<!-- harness:begin -->` is the project
*asking* for the block to be managed, and the block itself says so - "Edit the
harness upstream, not this block." So an upgrade rewrites what is between them,
and touches nothing else in the file: no markers, or content outside them, and it
is the project's. A project that wants the section for itself deletes the markers,
which is exactly what the three customised consumers had effectively done by never
receiving them.

For a while the code did neither: only `install` ever rewrote the block, so a
marked section that promised to be managed went stale on every upgrade. The cost
was not cosmetic - a skill added upstream reached Claude Code through
`.claude/skills` and stayed **invisible to every agent that reads `AGENTS.md` by
path**, which is the portability the whole harness is built on.

**A template owns the commands, never the method.** `templates/mandatory-steps.md`
is written once and becomes the project's, which is right for what it decides and
wrong for what it explains: a procedure parked there never receives an upgrade
again. That is what happened to runtime verification - the loop's step 5 carried
the whole method, so three consumers each drifted their own way and no
improvement could reach any of them. The method moved into
`skills/runtime-verification/`, vendored like the gate; the template kept its
`TODO(harness)` markers, which are the commands. When a template paragraph
explains *how* rather than deciding *what*, it belongs upstream.

**`doctor` detects rather than imposes.** It reports what the repository already
enforces, what drifted, what templates are unfilled, and which user-level tools
are missing. It changes nothing. That posture came out of writing a duplicate
boundary checker for a repository that already had a better one.

**Machine over prompt.** Where a rule can be enforced by a tool, the tool is the
rule and the document is only its explanation. This is why the enforcement is a
git hook and not a paragraph asking the agent to behave.

**Self-hosting: decided, yes.** `norma` installs its own harness. The gate parses
every shell file and runs what `impact.map` requires; the hook is real, so a branch per
change applies here too. Before this, the loop imposed on the consumer repositories ran
here on nothing but discipline - and discipline is exactly what the harness exists
to replace.

Two adaptations the contract could not express on its own:

- **What the enforcement rests on selects everything.** `impact.map` narrows a
  change to the groups of the suite that cover it, and answers `FULL` for the gate,
  the hook, the harness's own files and the policy files. A name that is not a group
  runs the whole suite, and says so rather than pretending to filter.
- **The skills are symlinked, not vendored.** `.agents/skills/<name>` points at
  `../../skills/<name>`: this repository is their source, and a copy inside it
  would be a second version that drifts. The link stays inside the repository, so
  `doctor` is satisfied and a clone resolves it.

  **The installer knows this about itself**, rather than leaving it as a
  convention nobody enforces. When the repository it is acting on *is* norma,
  vendoring a skill means creating that link, repairing one that points at a skill
  which moved, and refusing to replace a real directory someone put there.

  It asks that in two ways, because one is not enough. Paths, resolved physically,
  since the CLI reaches its home through `cd ..` while git reports the real one.
  Then shape - `bin/norma`, `core/verify`, `skills/` - which catches what paths
  cannot: **a git worktree or second checkout of norma driven by the installed
  CLI**. The paths differ there and the repository is still norma, and this harness
  is the one telling everyone to work in worktrees, so that tree gets made. It does not merely tolerate the links: it
  creates them, because otherwise self-hosting is maintained by hand and every
  skill added upstream needs two symlinks made by whoever remembers.

  Until that existed, `norma upgrade` run in this tree silently turned all eleven
  links into copies - undoing the decision above, in the one repository where no
  consumer would ever notice, and leaving the stale stamp that made it visible.

**Evidence is recorded by whatever produced it, and never reduced to a score.**
The run's evidence log is written by the gate for its own verification, by the
runtime verification for its own verdict, by the review for its own coverage and
findings - never by an agent summarising all three afterwards. That is the same
rule as "a stage reported as done without the command output behind it", moved to
a place a machine reads. And the ordering it implies is deterministic evidence
first, independent review second, self-report last, which is why the review event
carries counts and a verdict while the findings themselves stay in the report,
with their file, their line and the input that triggers them. A number cannot be
argued with, which is precisely what makes it useless as a review.

**shellcheck is not in the gates**, deliberately. It is not installed here, and
wiring in a linter nobody has means the gate changes behaviour the day somebody
installs it. Adopting it means paying its findings in the same change.
