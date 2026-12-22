# norma

`norma` installs and maintains the task harness in a repository: one loop, one
verification gate, one skill library, identical whichever agent is driving,
enforced by git rather than by any single agent's hook system.

This file is the index for every agent working here. It is short on purpose: it
points at the document that owns each topic instead of repeating it.

## Required reading before any change

1. [`docs/01-architecture.md`](docs/01-architecture.md) - the pieces, and the
   **ownership boundary** the whole design rests on. Mandatory before touching
   anything under `core/` or `bin/`; getting it wrong means an upgrade destroys a
   consumer's decisions, or the consumers drift apart.
2. [`docs/02-flows.md`](docs/02-flows.md) - what `install`, `upgrade` and `doctor`
   do step by step, plus **every refusal** the gate and the hook can produce and
   the reason each one exists. Never soften a refusal without reading why it is
   there.
3. Then the document that owns your area:
   [`docs/03-skills.md`](docs/03-skills.md) for `skills/`,
   [`docs/04-testing.md`](docs/04-testing.md) for `test/`.

The documents under `docs/` are the source of truth. Where code and documentation
disagree, the documentation wins and the disagreement is a finding to report.

## Project shape

```
bin/norma          the CLI: start | install | upgrade | doctor | home | version
install.sh         installs the CLI itself from a release tag; Homebrew is the other route
core/verify        the verification gate, vendored into projects unchanged
core/run           the task run context: one identity across the sessions a task takes
core/land          lands a pull request once its CI is green, and its companion after it
core/pre-commit    the git hook that makes the gate binding
profiles/*.sh      prefab config.sh per stack: flutter, node, pnpm-turbo, python
skills/            the canonical skill library, vendored into projects as real dirs
templates/         the documents a project owns after the first write
test/run.sh        the whole test suite, one place
site/              the landing page on GitHub Pages, the README demo (demo.tape) and the social preview
VERSION            the vendored-content version, stamped into each project
```

## Non-negotiables

- **POSIX sh only** in `bin/` and `core/`. No bashisms, no arrays, no `[[`. It has
  to install into a Flutter repo and a Python one with nothing on the machine.
  Check with `sh -n` before running anything.
- **Never widen what the harness owns.** The ownership table in
  `docs/01-architecture.md` is the contract. A file the project owns is written
  once and never touched again.
- **Every behaviour change to `core/` or `bin/` lands with a test.** The gate and
  the hook are the pieces that do the enforcing; they had no coverage at all until
  late, which was the worst gap in this repository.
- **`scripts/harness/verify --changed` passes before you commit**, and its count goes
  in the commit message. It runs what `impact.map` requires, which for most changes
  here is the whole suite, several minutes even in parallel: so once per final tree,
  after the review's fixes and with `master` already in, and one run covers the
  commits that split that tree. While iterating, run the group you are changing
  (`test/run.sh <group>`). A bug that is hard to reproduce or a risky change gets
  every run it needs. The order is step 4 of
  [`docs/harness/mandatory-steps.md`](docs/harness/mandatory-steps.md); how the suite
  runs, [`docs/04-testing.md`](docs/04-testing.md).
- **Bump `VERSION`** when vendored content changes - `core/`, `skills/`,
  `profiles/`, `templates/` - so `doctor` can tell a consumer it is behind.
- **`--docs-only` is for the paths in `HARNESS_DOCS_ONLY_PATHS`** (in
  `scripts/harness/config.sh`): three named files in `docs/` and
  `docs/proposals/**` - a new document goes on that list first. Everything else here is shipped, tested, read by a test
  (`README.md`, `docs/03-skills.md`) or policy (`AGENTS.md`, `docs/harness/`), and
  the gate refuses: verify those with `--changed`.
- **English** for code, comments, commit messages, skills and templates. These
  documents are in English too.

## The loop applies here, enforced

The full procedure for any change is
[`skills/run-task/SKILL.md`](skills/run-task/SKILL.md) - the same one this
repository installs elsewhere, chaining orient, enrich, branch, plan, implement,
verify, review, document and hand over, and stopping at the three points where a
human decides. `.agents/skills/run-task/SKILL.md` resolves to it too, so an agent
that only knows the vendored path finds it.

[`skills/auto-run-task/SKILL.md`](skills/auto-run-task/SKILL.md) is the same loop
for a phase handed over unsupervised: same stages, same gate, each stop replaced by
a decision it records, ending at an open pull request. Use it only when the human
asked for it, and read `docs/harness/mandatory-steps.md` step 9 first.

`norma` installs its own harness, so the gate and the hook are real here:

```
scripts/harness/run start <branch name>          # right after creating the branch
test/run.sh <group>...                           # while iterating
scripts/harness/verify --changed                 # once, on the final tree
scripts/harness/verify --docs-only               # HARNESS_DOCS_ONLY_PATHS only
scripts/harness/run close                        # last, after the final verification
```

`.githooks/pre-commit` refuses `master`, a missing or stale stamp, and code
committed against a docs-only stamp - so a branch per change is the rule here as
it is everywhere else. After a fresh clone: `git config core.hooksPath .githooks`.

The binding checklist is [`docs/harness/mandatory-steps.md`](docs/harness/mandatory-steps.md),
and [`docs/harness/architecture-rules.md`](docs/harness/architecture-rules.md) is
the adoption map - which, honestly, adopts neither shared reference and says why.

`.agents/skills/<name>` symlinks to `../../skills/<name>` rather than being a
copy: this repository is the source of those skills, so vendoring them into
itself would duplicate content that could then drift. The links stay inside the
repository, which is what `doctor` requires.

## Consumers

A repository that installs norma picks up a new version with `norma upgrade`. This
repository does not list its consumers. Propagation rules - including when **not**
to propagate - are in `docs/02-flows.md`.
