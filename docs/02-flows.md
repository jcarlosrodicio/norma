# 02 · Flows

## Installing norma itself: `install.sh` and Homebrew

Two routes put the CLI on a machine, and both install a **release tag**, never
whatever `master` holds that day.

- **Homebrew** - `brew install jcarlosrodicio/tap/norma`, from the
  [tap](https://github.com/jcarlosrodicio/homebrew-tap). Its launcher execs
  through `opt/norma/libexec`, not the versioned Cellar path, because `norma start`
  writes its own home into a new project's `AGENTS.md` and a Cellar path dies with
  the next upgrade. The tap's daily `brew bump` workflow opens a pull request when
  a newer release exists here.
- **`install.sh`** - clones the latest release, or `NORMA_VERSION`, into
  `NORMA_HOME` (default `~/.local/share/norma`) and links `bin/norma` from
  `NORMA_BIN_DIR` (default `~/.local/bin`). Run again, it fetches and checks out
  the requested release in the same checkout. "Latest" is decided by version, not
  by text order, and only tags shaped `X.Y.Z` count. Needs git and nothing else.

A release, then, is a tag plus a GitHub release. Nothing reaches users until
both exist.

## `norma start [<directory>]`

The front door of a project that does not exist yet. It needs no repository and
no harness, creates the directory if it is not there, and writes one file: an
`AGENTS.md` holding the absolute path of `skills/start-project/SKILL.md`, plus the
`CLAUDE.md` symlink. Then the human opens an agent there and says what they want to
build - every agent reads `AGENTS.md` (or `CLAUDE.md`) on the way in, so nothing has
to be typed or pasted.

It has been exercised end to end twice - a web application and a CLI - from the
empty directory to a repository with its documents, its roadmap, the harness
installed and `doctor` clean. What that found is in `start-project` itself: the
founding commit below, and the fact that the note must be **overwritten** rather
than appended to, or the first thing anyone reads about the project is an
instruction to start it.

It refuses when `AGENTS.md` already exists: that is a project that has started, and
its route is `install` plus `harness-setup`. The note is temporary and carries
`<!-- norma:start -->` markers so the procedure can recognise and replace it with
the project's real index.

## `norma install [--profile <name>] [--dry-run]`

Run inside the target repository. `--dry-run` prints the plan and writes nothing;
use it first on a repository that already has content.

1. Require a git repository, and resolve the profile - detected or `--profile`.
2. Vendor `core/verify` → `scripts/harness/verify` (0755), `core/run` →
   `scripts/harness/run` (0755) and `core/land` → `scripts/harness/land` (0755).
3. Write `profiles/<p>.sh` → `scripts/harness/config.sh` **only if absent**.
4. Vendor `core/pre-commit` → `.githooks/pre-commit` (0755), `core/pre-merge-commit`
   → `.githooks/pre-merge-commit` (0755, **only if absent** - a project may have
   its own), and `git config core.hooksPath .githooks`.
5. Stamp `VERSION` → `scripts/harness/VERSION`.
6. Vendor each skill → `.agents/skills/<name>/` as a real directory, and create
   `.claude/skills/<name>` → `../../.agents/skills/<name>` (repository-relative,
   so a worktree resolves it).
7. Write the templates - `docs/harness/mandatory-steps.md`,
   `docs/harness/architecture-rules.md`, `openspec/config.yaml`, and `REVIEW.md`
   at the repository root - **only if absent**. An existing one is left byte for
   byte as it is, and so is a symlink at that path, dangling or not: copying
   through it would write outside the repository. A `review.md` in another case,
   on disk or tracked, means no `REVIEW.md` is written at all - git and the review
   read the exact name, and on a case-insensitive checkout the new file would land
   on the old one.
8. `AGENTS.md`: create it with the harness block if missing; inject the block
   between markers if the markers are there; **leave it alone** if the file
   already documents the harness under any heading.
9. `CLAUDE.md` → `AGENTS.md` if absent. Without it Claude Code loads nothing and
   the whole harness is dead letter, because it autoloads only `CLAUDE.md`.
10. Ensure `.gitignore` carries `.harness/`, `.tgrep/`, `.codegraph/`.

Installing twice changes nothing - there is a test for it.

**Neither `install` nor `upgrade` writes through a symlink that leaves the
repository or points nowhere.** `cp`, `chmod`, `>` and `>>` all follow one, and so
does a write into a directory reached through one, so a `scripts`, `docs/harness`,
`.agents`, `AGENTS.md` or `.gitignore` linked elsewhere would have the harness
create or overwrite a file somewhere else on the machine. Every write checks its
destination first (`safe_dest`) and the run stops with `refusing to write <path>`
and exit 2. A link that stays inside the repository, like `CLAUDE.md` ->
`AGENTS.md`, is written through as before; the links the harness itself replaces -
`.claude/skills/<name>`, `CLAUDE.md` when it dangles, the self-hosted
`.agents/skills/<name>` - are replaced, never followed.

## `norma upgrade [--force]`

Re-vendors only what the harness owns: the gate, the run context, the land
script, the two hooks, the skills, the version stamp, and the `AGENTS.md` block
**when the markers are
there**. It never
touches `config.sh`, the documents, `openspec/config.yaml` or `REVIEW.md` - not
even to create a `REVIEW.md` the project does not have, `--force` included. A
project installed before it existed gets one from `harness-setup`, which copies
the template and interviews for it. `pre-merge-commit` is written only when it is
absent: the project owns one, if it has one.

Three details that are each there for a reason:

- **The `AGENTS.md` block is refreshed only between `<!-- harness:begin -->` and
  `<!-- harness:end -->`.** Those markers are the project's opt-in; without them
  the file is untouched, down to not appending a block to one that lost it. The
  block announces itself as managed, so leaving it stale - which is what happened
  while only `install` rewrote it - made a new skill invisible to every agent that
  reads `AGENTS.md` by path, however correctly it had been vendored.

  Everything outside the pair survives verbatim: the architecture notes above it,
  the release process below it, the project's own conventions. **Unless the pair
  is not a pair**, which is why that is now a refusal - see below.
- **In norma's own repository, vendoring means linking.** `skills/` there is the
  source, so a copy under `.agents/` would be a second version of it. The
  installer detects that it is acting on its own home and creates, repairs and
  leaves the symlinks alone accordingly - see the self-hosting note in
  [`01-architecture.md`](01-architecture.md). Everywhere else, a copy is exactly
  what you want, and nothing changes.
- **`.claude/skills/<name>` is repaired, not merely created.** The old check asked
  whether something was there, never whether it pointed at the right place, so a
  link left dangling or aimed elsewhere survived every upgrade. A real directory at
  that path is still left alone: that is how `openspec` ships its own skills, and
  deleting them is not the harness's business.
- **The version stamp is written last**, and that order is load-bearing rather than
  incidental. The local-edit guard below decides by comparing the repository's
  stamp against the upstream version, so stamping first would answer its own
  question and clobber every local edit silently.

If an owned file was edited locally and upstream has not changed, it reports and
keeps the local edit instead of clobbering it; `--force` replaces it. When upstream
*has* changed, the upgrade replaces it - deliberately, and so far without saying
that a local edit went with it.

### The refusal that guards the block

`AGENTS.md` is rewritten only when the markers are **exactly one of each, each on
its own line, matching to the byte, begin before end**. Anything else - a begin
with no end, an end carrying one trailing space, a duplicated marker, the two in
the wrong order - and the whole file is left alone with a message saying what is
wrong and how to fix it.

That is not defensiveness. The rewrite copies everything up to the begin marker,
inserts the block, and resumes at the end marker; with nothing to resume at, it
**deletes the rest of the file** - the release process, the house conventions,
whatever lived below. It did exactly that until this refusal existed, and a single
trailing space was enough to trigger it. The failure was silent and the damage was
somebody else's content, which is the worst combination a tool can offer.

`--dry-run` prints the whole plan, the links included. A plan that announced a
skill but not the link an agent reaches it through was worse than no plan: it read
as complete.

### Crossing into 0.29.0: the stamp changes name

The 0.29.0 gate writes `.harness/stamp` and removes the 0.28.0 `.harness/verified`
on its first run; `.harness/` is per worktree, not per branch. So after a v2 run, a
branch still on 0.28.0 in the same worktree finds **no stamp** and its hook
refuses - the safe answer, and one more `verify` on that branch. The other way
round, a 0.28.0 stamp still commits under the 0.29.0 hook, on the 0.28.0 rules,
until the next minor version. Verify the upgrade commit with the gate it brings:
a stamp the old gate wrote before the upgrade is older than the files the upgrade
rewrote, and the hook refuses it.

**The upgrade commit needs `--full`** from 0.29.0 on, and so does the install
commit. Both change `scripts/harness/` and `.githooks/` - the gate itself - which
`--docs-only` now refuses: a change to the mechanism that verifies is verified by
the full suite, once per upgrade. `norma upgrade` prints the command:

```sh
scripts/harness/verify --full
```

### When not to propagate

Learned the hard way. **Do not upgrade a repository that carries unrelated work in
progress.** Three specific traps:

- Rewriting `.githooks/pre-commit` adds a file to somebody's pending change.
- Switching branches to reach `master` drags their uncommitted work with it,
  because uncommitted changes follow `HEAD` and belong to no branch.
- Worst: **running the gate there overwrites their stamp.** It names their whole
  working tree, their uncommitted files included, so their commit would pass with
  *your* verification - your selection of tests - vouching for code you never
  meant to test. A false green is worse than a refusal.

So: check `git status` and the current branch first, use explicit paths - never
`git add -A` - and if the tree is not yours, wait. Propagation is never urgent.

## `norma home`

Prints the installation directory and requires nothing - no repository, no
harness. It exists for the one skill that runs before the project does:
`$(norma home)/skills/start-project/SKILL.md`. Everything else is reached through
the vendored copy inside the repository.

## `norma doctor`

Changes nothing; exits non-zero when something is blocking. It reports:

- the gate present, and whether it matches upstream or was edited locally;
- `scripts/harness/run` present and executable, and **a run left open on another
  branch** - the gate does not refuse for that, deliberately, so this is the only
  place a human hears that the next task is about to collect its evidence under
  somebody else's identity;
- `scripts/harness/land` present and executable;
- the config contract complete, and whether it still has `TODO`;
- a **warning** while `land` waits for CI with no `HARNESS_LAND_REQUIRED_CHECKS`
  and no `HARNESS_LAND_VERIFY=local` (0.31.0): green would then mean any checks
  at all, and a code workflow switched off leaves only the ones that build
  nothing. The check reads the lines as written, unquoted, so a quoted value
  warns too;
- a **warning** with no `HARNESS_FULL_PATHS`, or an empty one (0.31.1): a change
  to a dependency manifest, a lockfile or a toolchain pin outside the code paths
  then runs no tests. It quotes the list of the profile detected for the stack,
  which every profile sets since 0.31.1 and a `config.sh` written before has
  commented out. Read as written, and the value must open with a double quote,
  as the hook reads it, so a single-quoted list warns too;
- a **warning** under `HARNESS_LAND_VERIFY=local` with no
  `HARNESS_DOCS_ONLY_PATHS` (0.31.1): mode B then lands no change without tests,
  documentation included: every pull request that touches no code needs the full
  suite, and with the built-in map so does one with code beside any path that is
  not code *(0.31.2)* - only a change of code alone keeps its selection. Read as
  written, in single or double quotes;
- a **problem** for a `[` or `]` in a path pattern (0.31.2, A5) - in
  `HARNESS_FULL_PATHS`, `HARNESS_SELECT_PATHS`, `HARNESS_DOCS_ONLY_PATHS`,
  `HARNESS_REUSE_INERT_PATHS`, `HARNESS_LAND_OWNER_PATHS`,
  `HARNESS_REVIEW_DEEP_PATHS`, `HARNESS_REVIEW_QUICK_PATHS` or
  `HARNESS_LAND_NO_CI`: such a pattern cannot be read, so what its list governs
  fails closed on every run. It names the list and the pattern, and the way out:
  a `?` or `*` in a list that asks for more (full, select, owner, deep), each
  name written out in one that lets a path through with less (docs, inert,
  quick, `HARNESS_LAND_NO_CI`), where a `?` would let more through. The
  assignment is read as written - indented, after `export`, over several
  quoted lines, a comment after it;
- the hook armed, by asking the gate - `scripts/harness/verify --check-hook`, the
  one implementation of that check. A gate from before 0.29.0 would read the flag
  as a test target, so with one of those doctor checks the old way, `.githooks/`
  and `core.hooksPath`, until the next upgrade. A missing or non-executable
  `.githooks/pre-merge-commit` is a **warning** rather than a blocking problem:
  the covered route (`--no-commit`, verify, `commit`) still works, but a
  conflict-free merge would then skip the gate;
- `CLAUDE.md` → `AGENTS.md`, and that `AGENTS.md` points at `run-task` and the gate;
- the templates, warning while `TODO(harness)` remains and naming
  `harness-setup` as the way to fill them; `REVIEW.md` the same way, except that
  a missing one is a note rather than a failure - the review runs on its own
  rules without it - and that a name in another case, or a `REVIEW.md` that is
  not a regular file, is a warning of its own;
- vendored skills present, and **any symlink that escapes the repository**;
- whether a linter or formatter config excludes `.agents` - vendored skills ship
  third-party files a linter will otherwise report as the project's own;
- **what the repository already enforces** - dependency linters, architecture test
  suites - so you wire it into `harness_gates` instead of duplicating it;
- machine-level prerequisites: `openspec`, `tgrep`, `rtk`, `codegraph`, and
  whether OpenSpec has an explicit workflow set. That set is **global**
  configuration in `~/.config/openspec/config.json`, not per project.

## The loop the harness imposes on a consumer

`skills/run-task/SKILL.md` chains it and marks the three points where it stops for
the human: after enriching, after planning, and before delivery.

```
orient → enrich → branch → plan → implement → verify → review → document → close → hand over
         ^stop   ^run     ^stop                                            ^run    ^stop
                  start                                                     close
```

`docs/harness/mandatory-steps.md` in each project is the binding checklist, with
that project's real commands - and, in its step 9, the `Landing:` line that says
whether the merge after a green CI is the owner's or the agent's, done with
`scripts/harness/land` either way.

**`close` is the stage that was missing.** The loop used to end at `document`, so
closing the phase in the roadmap and archiving the OpenSpec change happened - when
it happened - in a second branch after the merge. Both are ordinary file
operations that never needed the pull request merged, and splitting them cost a
branch, a review and a gate run each time, while the default branch carried code
whose delta specs had not been applied. The stage re-runs `verify` afterwards,
because an archive rewrites files and the hook rightly refuses content the
stamped tree does not hold.

**The review is briefed by the harness, not by the author.** Before `review`, the
orchestrator runs `scripts/harness/run brief`, which writes
`.harness/review-brief.md` from what nobody implementing the change wrote: the run
and its requirement, the change set and its stat against the authority with test
files flagged, `verify --explain` (impact, selection, profile), the stamp (tree,
mode, profile, targets, and whether its tree is HEAD's), the minimum tier from
`land --tier`, a few focus lines from the paths, and pointers to `REVIEW.md` and
`docs/harness/`. What it cannot get - no run, no stamp, an `--explain` that fails -
it says. The reviewer can raise the tier and require more verification, never
lower it.

### The same loop with nobody watching

`skills/auto-run-task/SKILL.md` runs those same stages when the human handed over a
whole phase and left. The stops do not disappear - each becomes something the agent
does and records:

```
orient → enrich → branch → plan → implement → verify → review → document → close → deliver
         ^decide ^run      ^self-review                                     ^run    ^commit, push, PR, CI
                  start                                                      close
```

The run context matters more here than under supervision, not less: a phase run
unsupervised is implemented, reviewed and corrected across sessions nobody
watched, and that identity is what says they were one phase. The pull request
carries the run id and links the summary beside the autonomy log - the log says
what was decided, the summary says what was verified and by whom.

Three things bound it, and none of them may be softened:

- **It stops anyway for seven reasons** - the answer changes *what* is built rather
  than how; the phase needs something outside itself; it needs a credential or a
  new dependency; the step is destructive; the harness itself is what is blocking;
  the same failure survived two attempts; the roadmap and the repository disagree.
  When it stops it commits, pushes, does **not** open the pull request, and asks
  every question at once.

  **Its own model provider is not one of the seven**, and that had to be written
  down: a real run hit a concurrency cap, reported it as "my budget is exhausted",
  and used the budget it had invented to deliver a phase with half the tasks
  undone - on a plan that was billed for none of it. A rate limit is retried; if it
  persists the run is **interrupted, not finished**, and says so with the task in
  `tasks.md` where it stopped. Nothing here asks for parallel subagents either, and
  when a run chooses them the ceiling is the provider's concurrency limit minus
  two: one for the agent asking, one spare for whatever else shares the key.
- **It ends at an open pull request**, never at a deploy or a publish, and at a
  merge only where the project's `Landing:` line says `agent` - then through
  `scripts/harness/land`, and nowhere else. That pull request is the human's only
  review point, so removing it without the owner having said so would leave the
  run reviewed by nobody. Where it lands, the run ends when `land` exits, not when
  it starts: an agent whose turn ends while `land` waits in the background is not
  woken when it stops on a red check or a conflict, and nobody handles either.
  The loop template says so for new installs; a project installed earlier, whose
  step 9 sends `land` to the background unconditionally, edits its own copy.
  A red CI is not a finished run, and the failure is classified
  before it is touched: caused by this change, fixed and pushed again, twice at
  most; a flake, re-run without spending either attempt; already red on the base
  branch, escalated rather than fixed, because that repair would smuggle work from
  outside the phase into this pull request. Treating the three alike is how an
  unsupervised run burns its attempts on a flake, or "fixes" somebody else's
  breakage inside a phase pull request.
- **Every decision it took instead of asking is written down**, in
  `openspec/changes/<change>/reports/autonomy.md` and linked from the pull request -
  at the path the archive left it, `changes/archive/<date>-<change>/`, because
  `close` moves the folder before `deliver` writes that link. A dead link to the log
  is the same as no log.

`close` also has prompts that only a human can answer, and unsupervised nobody
does: `openspec-archive-change` stops on incomplete artifacts, unchecked tasks, and
whether to sync the delta specs. `auto-run-task` answers all three rather than
leaving them to chance - sync always, and unchecked tasks at that point mean the
phase is not finished rather than a prompt to click through. "Archive without
syncing" is the plausible wrong pick: it leaves the specs describing a system that
no longer exists, and looking finished.

The gate, the hook and the tests behave identically in this mode - an unsupervised
agent is exactly the case they were built for. What `auto-run-task` adds on top is a
refusal to game them: never `--no-verify`, never an edit to `verify` or the hook to
make a run pass, and never a failing test silenced instead of fixed.

Projects that run it need one edit to the file norma does not own: `Step 9 - Stop`
in their `docs/harness/mandatory-steps.md` has to name the exception, or the binding
checklist forbids the delivery the procedure requires. The template carries it for
new installs; an existing project edits its own copy.

## The one commit that precedes the rules

A project created by `start-project` cannot satisfy the hook on its first commit:
the gates in `config.sh` name a toolchain that phase 0 has not installed yet, so
`verify` cannot pass and there is no stamp to be had. The founding commit -
documents plus the harness, together - is therefore made with the hook overridden
for that single command:

```sh
git -c core.hooksPath=.git/hooks commit -m "..."
```

Not `--no-verify`, and not by unsetting `core.hooksPath`: both leave a repository
that is silently unarmed afterwards, which is the failure the hook exists to
prevent. The override applies to one command, nothing has to be re-armed, and the
next commit is already refused. The suite asserts all of that, including that
`install` arms through `core.hooksPath` rather than by writing into `.git/hooks` -
the day that changed, the documented bootstrap would break.

## Wiring CI

The local gate is a filter; CI is the backstop that runs on the final head. A
project with a selector can run its pull requests on the selection and still
keep the full suite running where it matters. This is a recipe, not a workflow
norma ships: the CI configuration is the project's, in whatever system it uses.

- **On a pull request, run `scripts/harness/verify --changed`**, after fetching
  the default branch with its history (on GitHub Actions, `fetch-depth: 0` on
  the checkout). The change set is computed against the authority commit, which
  needs the merge base to be there. Without the fetch there is no authority
  commit, and `--changed` refuses (exit 2) rather than guess - a CI step that
  cannot fetch runs `--full`. A default branch named other than `main` or
  `master` is found through `origin/HEAD`: `git remote set-head origin <name>`, or
  `git remote set-head origin --auto`.
- **On every push to the default branch, run `--full`**, and on a schedule - a
  nightly full run. A selection is only as good as the selector's mapping, and a
  test it misses is caught here, the same day, rather than never.
- **On a release, run `--full`.** What ships is verified whole.
- **Skip at step level, never at job level.** If CI decides a change needs no
  tests, let the job run and skip its steps, so the check exists and says what it
  did. A skipped job reports success to a required check without having run
  anything, and a workflow a path filter never started leaves no check at all.
  `land` reads **no checks as not green**, for the same reason.
- **`verify --files`** prints the change set the gate would use, so a CI step in
  another language - a selector, a reviewer router - reads the same set rather
  than recomputing it.

The local and the CI run can differ: the local origin may be stale, which only
widens the set, and CI has no untracked files. Both runs record their `base` and
`tree`, so a difference can be told from a defect.

That widening is about the change set, not the policy: a stale origin also makes
the authority commit older, and the policy applied is the one at that commit. Fetch
before verifying a merge, so the merge brings in the policy it will be judged by.

## Every refusal, and why it exists

### The gate

| Refusal | Exit | Why |
|---|---|---|
| No test target named | 2 | Naming the selection is part of the step: a reviewer must be able to judge whether the subset was right. |
| *(new in 0.29.0)* A target that is empty, starts with `-`, holds a control character or a newline, or is `FULL` | 2 | A target is a target. `--passWithNoTests` is an option that passes everything, a newline would forge a line in the stamp, and `--full` is how to ask for the full suite. An unknown `-x` option is a usage error for the same reason. |
| `--docs-only` with a path that needs tests in the change | 2 | The mode exists for documentation. Code, `scripts/harness/**`, `.githooks/**`, `config.sh`, the impact map when the default branch enables it, and anything matching `HARNESS_FULL_PATHS` or `HARNESS_SELECT_PATHS` need tests; *(new in 0.29.0)* the harness and the trigger lists used to pass. The refusal lists the paths and points at named targets or `--full`. |
| *(new in 0.31.1)* `--docs-only` under mode B - the default branch's `HARNESS_LAND_VERIFY=local` - with a path of the whole change, staged or not, not on the default branch's `HARNESS_DOCS_ONLY_PATHS`, or on it and a policy file or named like a test; or with no such list at all | 2 | Under mode B nothing but the gate's word stands between a change and the default branch, so "nothing that needs tests changed" by the code paths is not enough (D8): a manifest, a lockfile, a fixture, a migration or a schema outside `HARNESS_CODE_PATHS` needs none by that reading. Only the default branch declares documentation; a branch's own list is never read. The refusal names each path and points at `--full`, which `--explain`, `--changed` (`FULL docs_undeclared`) and `land` all accept. |
| *(new in 0.29.0)* `--changed` with no authority commit | 2 | There is no change set, and nothing is enabled: a working tree's selector cannot switch itself on. Fetch the default branch, or name the tests. |
| *(new in 0.29.0)* `HARNESS_CODE_PATHS`, `HARNESS_FULL_PATHS` or `HARNESS_SELECT_PATHS` not one literal, double-quoted line; *(0.31.2)* in the default branch's `config.sh`, with no `harness_select` of its own, `HARNESS_IMPACT_MAP` too - absent or one literal line | 2 | The hook reads them with `sed`; a value that evaluates to something else would be read two ways - for the map, the hook would not count the map the gate enables as code. In the default branch's `config.sh`, `--full` still runs, to verify the fix. |
| *(new in 0.29.0)* A file marked `assume-unchanged`, or `skip-worktree` with the file present | 2 | The tree would name the indexed blob while the tests read the working copy. The paths are named, with `git update-index --no-assume-unchanged` / `--no-skip-worktree`. A sparse checkout's absent files are not refused. Event `reason=identity`. |
| *(new in 0.30.0)* `--files` or `--reuse` while a merge is in progress and its policy cannot be decided - it does not name exactly one head, the branch it brings in shares no history with the default branch, or the two bases do not descend one from the other | 2 | Which policy governs the merge commit cannot be decided, so the authority is `undetermined`: there is no base to compute a change set or an inert list against, and nothing narrower than the full suite can be justified. `--changed` and a named run are not refused - they run it as `FULL merge_undetermined`. |
| *(new in 0.29.0)* `--changed` with no selector enabled | 2 | Only a `harness_select` - or, *(new in 0.30.0)*, an impact map - on the default branch enables it: a change cannot switch on what narrows its own run. Name the tests meanwhile. |
| *(new in 0.30.0)* `--explain` with no authority commit, or while a merge's policy cannot be decided | 2 | There is no change set to explain without a base. Like `--files`, it only reads: no gates, no tests, no record, and the stamp is left as it was. |
| *(new in 0.29.0)* `--changed` with nothing changed against the authority commit | 2 | Nothing to verify, so nothing to vouch for. |
| *(new in 0.29.0)* `--files` with no authority commit | 2 | There is no change set without a base. Fetch the default branch; if it has another name, `git remote set-head origin <name>`. |
| *(new in 0.29.0)* `--reuse` with no authority commit, after a trust error, or with no `HARNESS_REUSE_INERT_PATHS` in the default branch's `config.sh` | 2 | The inert list lowers the bar, so only the default branch may declare it; a change that declares or widens its own changes nothing. Empty is the default: reuse is off until the project adopts it. |
| *(new in 0.29.0)* `--reuse` with no stamp on record, or only a 0.28.0 one | 2 | A run that starts removes the stamp and a failed one leaves none, so there is no evidence to reuse; a 0.28.0 stamp names no tree. |
| *(new in 0.29.0)* `--reuse` whose evidence does not hold: a stamp a gate did not write, or whose `evidence` is not its own tree; a `docs-only` stamp; another branch; a base that is `-`, in neither `HEAD`'s history nor - while a merge is in progress - `MERGE_HEAD`'s, or neither the authority commit now nor one it descends from through paths that are all on the inert list and clear the binding exclusions below (0.31.1; 0.31.0 took any path that needed no tests); an evidence tree git no longer has; no difference since it, or the stamp already naming this tree; a changed path that is not in the list, or is code, the harness, the hook, `config.sh`, a full trigger, a policy file (0.32.1: `docs/harness/**`, `AGENTS.md`, `REVIEW.md` and the rest no list can declare documentation) or named like a test, whatever the list says; a selection the selector now asks more of, or asks `FULL` of; a named selection with no selector enabled | 2 | Each is a way the tests on record would vouch for something they never covered. The refusal names the cause - every offending path - and prints the ordinary verification to run instead. The stamp is left as it was: it is still a true claim about its own tree. |
| *(new in 0.29.0)* A `HARNESS_FULL_PATHS` or `HARNESS_SELECT_PATHS` pattern that cannot be matched | 2 | A trigger list nobody can read would let the run narrow past it. |
| `config.sh` missing, or missing a contract function or `HARNESS_CODE_PATHS` | 2 | A gate that silently runs nothing is worse than no gate. |
| Not a git checkout | 2 | The stamp names the tree it verified, and only git can compute one. In 0.28.0 a run with no repository could still stamp. |
| The tree's identity cannot be computed, before the gates or after the tests | 2 | A stamp that names no tree vouches for nothing, and file times are not a substitute. Event `reason=identity`. |
| *(new in 0.29.0)* A nested git repository with no commit (`git init vendor/x`) | 2 | The identity case most likely to meet in practice: a tree names a nested repository by its commit, and this one has none, so `git add -A` fails on it. The gate names the directory and the remedy - ignore it in `.gitignore`, or commit in it. 0.28.0 never looked and stamped. Event `reason=identity`. |
| The tree changed during the run - a gate or a test wrote a non-ignored file, or a git filter (clean/smudge, eol conversion) is not deterministic | 1 | The tests ran on a tree nobody is going to commit. The paths are listed, with both causes; make the output ignored, keep it, or make the filter deterministic, and verify again. Event `reason=tree_changed`. |
| *(new in 0.30.0)* The authority commit, its `config.sh` or the task run changed while the tree was verified | 1 | The stamp would claim a policy and an identity it no longer has. The authority is recomputed, its `scripts/harness/config.sh` blob id and the `run_id` in `.harness/run.json` are compared with the values read at the start; a difference publishes nothing and records `reason=authority_changed`, `config_changed` or `run_changed`. |
| *(new in 0.30.0)* Another verification is still running in this worktree | 2 | One gate run at a time, per worktree (#59). Two would race on the same stamp, the same events and the same evidence; the second is refused instead of waiting, naming the holder's pid and `.harness/verify.lock`. A lock whose holder `kill -0` answers "No such process" for is recovered; a live pid, a lock with no readable pid, or a probe that failed for another reason is never taken, and the path is named so a human can remove it. |
| *(new in 0.29.0)* A `--reuse` that another run overtook: it started while the reuse ran, or the stamp changed as the reuse took it | 1 | That run may have failed on this very tree, and its start removed the evidence; publishing it again would resurrect it. Event `reason=withdrawn` or `reason=evidence_changed`. |

`--docs-only` judges the **staged** change when something is staged - that is the
commit being prepared, so an unrelated dirty tree does not block a documentation
commit - and the whole change when nothing is staged: *(new in 0.29.0)* the change
set from the authority commit to the tree being verified, committed work
included, which is the set `--changed` reads. A branch that already committed code
stages its documentation before `--docs-only`, or verifies with targets - except
under mode B, where `--docs-only` always judges the whole change, as `land` does
(0.31.1).

*(New in 0.29.0)* A selection that cannot be trusted is not refused: it **falls
back to the full suite**, printed (`harness: the selection falls back to the full
suite: FULL <reason>`) and recorded as `mode=full` with that reason - a full
trigger path, `git_error`, `trust_error`, `selector_failed`, `selector_empty`,
`selector_invalid`, `selector_missing`, `merge_undetermined`, under mode B
`docs_undeclared` and `docs_unreadable` (0.31.1), or the selector's own
`FULL <reason>` - the impact map's `unmapped:<path>` among them, which under mode
B also names a path beside code that is neither code nor declared documentation
(0.31.2; `docs/01-architecture.md`, "The impact map").

A **trust error** - the default branch's `config.sh` could not be evaluated in
the trusted read's empty directory - is recorded distinctly. The fallback it
causes is `selection=FULL trust_error` in the stamp, never the `FULL --full` of a
full suite somebody asked for. A `--full` asked for after one stays `FULL --full`:
how a run started and what trust it had are separate fields, and the event
carries `trust=error` in both cases. It is a limit, not a permission: nothing in
norma - the hook, `land`, the review tiers - reads `mode=full` as a reason to
land or to review less, so a full run after a trust error grants nothing a
requested `--full` would not. A
full suite that fails is a failed run. The rules are in "The selector", in
[`01-architecture.md`](01-architecture.md).

The **floor guard** that runs after the tests is not on this list on purpose: it
reports a lowered bar and refuses nothing, for the reasons in
[`01-architecture.md`](01-architecture.md). Making it a refusal is a decision
that waits for its own records to show it is precise enough.

**None of the refusals above the identity rows reaches the run's evidence log**, and the gate is written
so that it cannot: the recording is armed only once the gate is about to do real
work. These are the harness being pointed at the wrong thing, not a verification
that happened, and a log that counted them would report a task as having verified
three times when it verified once. **Nor do they touch the stamp**: a run refused
for its arguments leaves the existing one as it was.

The rows from "The tree's identity cannot be computed" down are verifications
that started, and they are recorded, with their reason. **A verification that
starts removes the stamp first**, so these, a failing
gate or test, and an interrupted run all leave no stamp of their own - never an
older one that predates the failure. Until 0.30.0 an earlier run still in progress
could finish later and publish its own stamp; the per-worktree lock is what
removed that case. In 0.28.0 the old stamp survived a failure.
`--floor` never touches the stamp.

*(New in 0.29.0)* **`--reuse`** is judged before it starts, so every refusal of its
evidence leaves the stamp in place and records nothing; once it starts, it takes
the stamp and runs the static gates, never the tests. Its stamp is `mode=reused`
and names the tree the tests ran on; the hook accepts it exactly as a fresh one.
What it proves and what it leaves to the project - that no test reads an inert
path - is in "Reuse after inert-only changes", in
[`01-architecture.md`](01-architecture.md).

### The hook

| Refusal | Why |
|---|---|
| On the default branch | Work belongs on a branch; the project's convention names it. |
| No stamp | Nothing was verified. |
| `.harness/stamp` unreadable, not `norma.stamp/2`, a key missing or repeated, or a `tree` that is not a tree | A stamp that cannot say what it verified vouches for nothing. **It never falls back to file times**, even with a 0.28.0 stamp beside it. |
| *(new in 0.29.0)* The stamp was made on another branch | A stamp vouches for the branch it was made on. The case it costs is verifying on `master` and then `git switch -c` - the order the loop already forbids. |
| *(new in 0.29.0)* The stamp's base is not an ancestor of `HEAD` | It was verified against a history this branch no longer contains. Not read while a merge whose authority can be computed is being committed - the rule below is stronger there - and a checkout with no default branch keeps it. |
| *(new in 0.30.0)* A merge is being committed and the stamp's base is not the authority the merge brings in | A merge commit is the one commit that cannot be verified under the policy it introduces: its authority is the newer of the two bases the merge joins, so a stamp made against the pre-merge one is evidence for a policy this commit replaces - and being an ancestor of `HEAD` is exactly what it is. The message names the authority and says to verify again, "this merge brings in `<B>`'s policy". When the merge's policy cannot be decided - it does not name exactly one head, the branch it brings in shares no history with the default branch, or the two bases do not descend one from the other - only the full-suite run is accepted, with no base, the `FULL merge_undetermined` stamp; a docs-only one is refused, it vouches for no test. A merge bringing in no newer policy has both bases equal and passes. This reaches only a merge git completes with `git commit` - see what the hook cannot see, below. |
| *(new in 0.30.0)* The stamp's base is `-`, no merge is in progress, and a base can be named now | A run writes `base=-` when no base can be named for it - this branch shares no history with a default branch the checkout knows, the checkout knows none, or git cannot compute the merge base, as on an unborn or shallow branch - and also when the merge it records brings a policy that cannot be decided, the cases the row above lists. No merge in progress and a base nameable now rules out every one of them, so the stamp was made somewhere this checkout no longer sees - a `MERGE_HEAD` planted by hand and removed before the commit - and a dash vouches for no policy at all. The message names that condition rather than a list of causes. Where no base can be named at commit time the rule does not fire and the dash is accepted. |
| The commit holds content that is not in the verified tree | Edited after verifying, staged by hunks into a version nobody verified, or brought in by an amend - new relative to `HEAD`, not to the commit the amend replaces. A moved submodule counts, `ignore = all` notwithstanding. Judged on content, not file times: a `touch` with no change passes. The refusal prints the previous selection, ready to paste. |
| `docs-only` stamp with a path that needs tests among the committed paths | A docs-only run with something staged judges only what is staged, so code edited before it can sit in its tree, and it vouches for no test at all. *(New in 0.29.0)* The set is the gate's: code, `scripts/harness/**`, `.githooks/**`, and the `HARNESS_FULL_PATHS` and `HARNESS_SELECT_PATHS` lists - read with `sed` from the working tree's `config.sh` and the stamp base's, never sourced. *(0.31.2, H-1)* And the impact map: `impact.map` and every literal `HARNESS_IMPACT_MAP` value, whether or not a map is enabled - the hook cannot run `config.sh` to tell - so a map edited, deleted, renamed or added after a partial docs-only run is refused, where the gate let it through before. |
| A git error computing the tree being committed, or comparing it | The comparison is the evidence; without it there is none. |
| A `.harness/verified` that is not one line of the 0.28.0 shape (and no `.harness/stamp`) | Only a 0.28.0 gate writes that shape. Anything else is no stamp a gate wrote. |
| *(0.28.0 stamp only)* Stamp older than a staged file | The 0.28.0 rule, kept for a stamp a 0.28.0 gate wrote until the next minor version. The hook says that stamp is not bound to content. |

A commit that holds **some** of the verified files is accepted, and the hook says
that its combination was not verified as a whole: no content in it went
unverified, but an intermediate commit of a series can hold a file without the one
it needs. The pull request's CI verifies the final head.

### `core/pre-merge-commit` - the merge commit

Git commits a merge that succeeds **without conflicts** itself, and for that one
it runs `pre-merge-commit` and never `pre-commit`. So norma installs
`.githooks/pre-merge-commit`, which **always refuses** (#57): the index already
holds the merge result, no stamp names that tree, and the message says what to do -
verify the merged tree, then `git commit`, which runs `pre-commit` with
`MERGE_HEAD` present and the merge rules above judge the authority it brings in.
**Git leaves the merge in progress** after the refusal, which is what makes that
route work; it is a test.

It reimplements nothing. A copy of the hook's rules inside it would be a second
thing to keep right, and the gate is the only place they belong.

- `--no-verify` skips it, as it skips every hook.
- A merge with `--no-commit`, or one whose conflicts were resolved, never runs it:
  the later `git commit` runs `pre-commit`, which is the route it demands anyway.
- A fast-forward creates no commit, so git never asks.
- `rebase`, `cherry-pick` and `am` create no merge commit, so it never runs there.

It is **written only if absent**; a project's own `pre-merge-commit` is kept, and
an upgrade never replaces it. `doctor` warns while it is missing or not
executable, and `verify --check-hook` reports it with the other hook findings; a
finding never changes a verification's verdict.

What the hook cannot see: a commit made with `--no-verify`, the operations that
run no `pre-commit` hook (`cherry-pick`, `rebase`, and a merge whose
`pre-merge-commit` is the project's own or has not been installed yet), and an
amend of a commit that entered either way - it is judged only on what is new
relative to `HEAD`, so it keeps the unverified content it already had.

### `install.sh`

| Refusal | Exit | Why |
|---|---|---|
| A `norma` link in `NORMA_BIN_DIR` that points anywhere else | 1 | It is somebody's working copy - a development clone, another install - and repointing it changes what they run without telling them. |
| A file, not a link, where the link would go | 1 | It is not ours to overwrite. |
| A `NORMA_HOME` that exists and is not a git checkout | 1 | It holds somebody's files. |
| No release found, or the repository unreachable | 1 | Installing an untagged `master` is the thing the script exists to avoid. |

Every refusal is decided **before** anything is cloned or linked, so a refused run
leaves the machine as it found it.

### The run context

| Refusal | Exit | Why |
|---|---|---|
| `start` while a run from another branch is open | 2 | A different branch is a different task. Letting the old context attach itself silently would make every later correlation a lie, and a lie a machine believes. |
| A change slug with anything but letters, digits, `.`, `_` and `-` | 2 | It reaches a JSON file and a path. |
| `--kind` outside `production` and `benchmark` | 2 | The distinction is the contract; a third value is a typo. |
| An event key that is not lowercase, or a field that is not `key=value` | 2 | The log is read by machines, and a malformed line is found weeks later by whoever needed it. |

Everything else here refuses nothing on purpose. `status` without a context is not
a failure, `event` without one writes nothing and exits 0, `close` with nothing to
close says so and exits 0. The absence of a run is a **normal, supported state**:
it is what a project that upgrades and never adopts this sees, and what any agent
working outside a repository sees.

### The land script

| Refusal | Exit | Why |
|---|---|---|
| No pull request, more than one companion, a companion not written `<owner>/<repo>#<n>`, or the pull request named as its own companion | 2 | A typo would land the wrong pull request. |
| `HARNESS_LAND_METHOD` other than `merge`, `squash` or `rebase` | 2 | Decided before GitHub is asked anything. |
| A `!` negation in `HARNESS_LAND_NO_CI` | 2 | Half-honouring it could skip the wait for a path CI does run on. |
| A `!` negation in `HARNESS_LAND_OWNER_PATHS` | 2 | Half-honouring it could hand an agent a path the owner kept. |
| `HARNESS_LAND_FIXED_PATHS` other than `agent`, `all` or unset | 2 | A typo must not hand the harness's paths to an agent, nor silently fail to. |
| Under `Landing: agent`, without `--owner`: a pull request touching the harness's own paths (with `HARNESS_LAND_FIXED_PATHS=agent`, only `scripts/harness/` and `.github/workflows/`; with `all`, only `scripts/harness/`; and never `scripts/harness/` for a norma upgrade identical to the norma installed here) or `HARNESS_LAND_OWNER_PATHS` - in any case, by its name or its old one - whose floor guard finds the bar lowered, whose files, file count, head or floor cannot be read here, or with more files than GitHub lists; or a companion touching the harness's own paths | 1 | The change sets the bar, not its author: an agent cannot lower the gate, edit the loop or touch what the owner kept, and land it itself - the loop and the agents' files aside when the owner handed them over with `HARNESS_LAND_FIXED_PATHS=agent`, the workflows too with `all`, and a norma upgrade, which sets no bar of its own. The message names the reason and `land --owner <pr>`, the command the owner lands it with. |
| Under `Landing: agent`, without `--owner`: no default branch, no `config.sh` on it, or a `config.sh` that fails when evaluated - a line that fails, an unset variable, a syntax error | 1 | Its settings are not known, and the defaults require no review and keep no path for the owner: landing as an agent on them would turn a doubt into a pass. The owner lands it with `land --owner <pr>`, with the defaults; `--landing <pr>` answers `owner`. |
| Under `Landing: agent`, without `--owner`: a comment or review from the repository's own people whose first line starts `Owner review`, whatever its verdict, read before the CI wait and again before each merge; or comments or reviews that cannot be read | 1 | The owner and the agents share one account, so this line is how the owner takes one pull request back. A comment can take a merge away, never grant one; only `--owner` lands it. Its limits - a comment edited or deleted, the seconds before the merge - are in `01-architecture.md`. |
| `HARNESS_LAND_REVIEW` other than `required` or unset | 2 | A typo would silently turn the requirement off. |
| With `HARNESS_LAND_REVIEW=required`: no `norma/review` on the head, one that is not `success`, or one that cannot be read | 1 | A review vouches for one commit; a head without a passing verdict is one nobody vouched for. Asked before the CI wait, and `--owner` does not replace it. The message names `land --review`. |
| `--review` without exactly a pull request, `blocking=<n>` and `unresolved=<n>` - and, optionally, `tier=<deep\|standard\|quick>` | 2 | A verdict a machine reads has one shape. |
| `--review` from a checkout that is not the pull request's head, or with changes to tracked files, staged or not, or whose head cannot be read | 1 | The verdict is posted for the commit checked out, so that is the commit it has to be. Untracked files are not read: a worktree always has some. |
| `--review` that GitHub refuses to post | 1 | Said, so nobody assumes a verdict that is not there. |
| `HARNESS_REVIEW_TIERS` other than `on` or unset; with it on, `HARNESS_REVIEW_MAX_ROUNDS` that is not a whole number of 1 or more | 2 | A typo would silently turn the tiers, or the round budget, off. Decided before GitHub is asked anything. |
| With `HARNESS_REVIEW_TIERS=on`: `--review` without `tier=<deep\|standard\|quick>` | 2 | A verdict that names no tier cannot be held to a minimum. |
| With `HARNESS_REVIEW_TIERS=on`: `--review` with a tier below the pull request's minimum - a Deep path, an owner path, a verification mechanism, a lowered or unchecked floor, a doubt about its files, or a file that needs tests or is an agent instruction for quick | 1 | The change sets the depth of its review, not its author. The message names the files and the reasons, and nothing is posted. `land --tier <pr>` says the minimum beforehand. |
| With `HARNESS_REVIEW_TIERS=on`, at the merge: a passing `norma/review` that names no tier or minimum, or whose tier is below its recorded minimum or below the minimum its files set now | 1 | A status anyone can post is held to both minimums: the one recorded at `--review`, which carries the floor judged at the head, and the one its paths set, recomputed. |
| With `HARNESS_REVIEW_TIERS=on`, under `Landing: agent`, without `--owner`: as many failing `norma/review` rounds on the pull request's commits as `HARNESS_REVIEW_MAX_ROUNDS` - "did not converge" - or rounds that cannot be counted: a force push or a change of base in its timeline, more than 250 commits, or a read that fails. Counted again after CI, right before the merge | 1 | A review still blocking after its budget is a question for the owner, not a fourth round. Rounds that cannot be counted could hide failures; a changed base can bring in another pull request's failing verdicts - a stacked one whose parent was squash-merged - so an incomplete history is the owner's too. Its limits - a forgeable status, a count that is a lower bound - are in `01-architecture.md`. |
| The head moved while the files were read, or moved by more than `land`'s own update to its base | 1 | The files checked must be those of the head the merge is pinned to. Run it again. |
| The pull request or the companion closed without merging, the companion already merged while the pull request is open, or a state that cannot be read | 1 | Checked for both before anything merges, so a closed companion never leaves half a delivery. A state that cannot be read is said as such - this run merged nothing, and whether the pull request is merged is not known - never as "not open". |
| The pull request already merged - `land` run again after a merge whose answer never came, or after a run killed past it | 0, 1 or 3 | Nothing is merged again, and a merged pull request is never taken as `land`'s own on its state alone. What it is held to is what `land` recorded on the pull request when it merged - never `config.sh`, which, read from the base as fetched, may be the one the merge being judged brought in: under mode B, `land` posts its acceptance of the head before merging it (below), and that acceptance is the record of `land`'s intent to merge that head on local evidence, whatever mode `config.sh` says now. No acceptance of the merged head from the repository's own people - a land on CI evidence records none, or a person merged it: 1, `<repo>#<pr> was already merged as <commit> at <head> - this run merged nothing, and land has no record that the merge was its own: ... so it cannot be accredited` (owner decision I-1, C'). An acceptance: the tree it names is the bar, from any checkout - the commit it landed as with another tree is 3, `failure`; one whose tree cannot be read, or that is not on the base as fetched, 3, `error` - the incident as after any merge. Then this checkout's stamp: the one that acceptance names - tree, mode, run, and the merged head's tree - with its base in the landed commit's history: 0, `<repo>#<pr> was already merged as <commit> at <head>, with the verified tree <tree>, accepted by land (run <id>) - this run merged nothing`; its base not there: 3, `error`. No such stamp - another machine, a later verify - is a checkout that cannot accredit the merge, no sign of a problem: 1, saying the tree that landed is the accepted one, and nothing is posted. What this checkout cannot read is no fact about the merge, and leaves it unjudged: 1, nothing posted, `run land again to check it` - the head, the base branch, the comments, the commit it landed as, or a base that cannot be fetched here. The companion is never merged on such a run: its state is said, and one not merged makes it 1. What the evidence cannot tell: whether `land`'s merge, or a person's merge of the same head after the acceptance, made it; and an acceptance GitHub then refused stays on the pull request, so a later merge of that head on CI evidence - after the project left mode B - is still held to it. A `config.sh` the merge brought in that `land` does not take still stops every later run with 2 before the pull request is read: that blocks the judgement, it never changes it. One state read before the merge: a read can lag behind a merge made a moment ago, so a run again started within that lag may take a merged pull request as open - under mode B a check before the merge then refuses, saying nothing merged, and under mode A the pinned merge GitHub refuses reads back as merged at the pinned head, so 0; the next run reads it merged. A second read only narrowed that window. |
| The companion's repository takes no merge method its rules leave, or how it merges cannot be read | 1 | Checked before anything merges; the companion is merged the way its own repository takes, which may not be `HARNESS_LAND_METHOD`. |
| The pull request does not merge cleanly, or GitHub never settles whether it does | 1 | A conflicting pull request gets no CI run, so there is nothing to wait for. Bring the base branch in and run it again. |
| A head commit that cannot be read | 1 | Every merge is pinned to it; without it the merge would be unpinned. |
| The pull request's files cannot be listed, or `HARNESS_LAND_NO_CI` holds a pattern that cannot be read | 1 | An error would otherwise read as "touches nothing CI runs on" and skip the wait. A rename is listed by both of its names, so moving a file out of a path CI runs on still waits for it. |
| `gh` older than 2.50.0, where `gh pr checks` has no `--json` | 1 | `--json` on `gh pr checks` is how the checks' buckets are read at all, and Ubuntu 24.04 ships gh 2.45. Asked at the start of the merge path, before the CI wait and before any write: a gh that cannot answer would otherwise spend the wait and update the branch - a write - only to fail after it, leaving a head nobody asked for. |
| CI red - a check that ended `fail` or `cancel`, a job its workflow's `timeout-minutes` killed among them - or no check at all on a pull request that touches a path CI runs on | 1 | No check is not a pass, and neither is a cancellation: `gh` counts one as neither a failure nor a success, so the watch exits 0 with nothing that passed. What each check ended as is read from its bucket, and only `pass` and `skipping` are green - GitHub itself treats a skipped required check as satisfied, and a `neutral` conclusion, which `gh` files in `skipping`, counts as one too. The two are said differently: no checks names `HARNESS_LAND_NO_CI`, so a documentation pull request is not mistaken for a red one. |
| The checks on the head cannot be read, their buckets cannot be parsed, or the list comes back empty | 1 | The exit status of the watch is not the answer - that is what let a cancellation through - so an answer nobody can read has none, and silence is never green: the bucket read answers with a word for each case, and `land` takes only the one that means green, so an empty list is not green either. |
| Under mode A, a check named in `HARNESS_LAND_REQUIRED_CHECKS` did not pass - it never ran, it ended skipped and is not in `HARNESS_LAND_SKIPPABLE_CHECKS` (0.31.1), it ended neutral (0.31.1), or, written `<workflow> :: <job>`, no job of that workflow ran it - or the checks cannot be read to tell | 1 | Green is only as good as the checks that ran. A code workflow switched off on the server leaves the planning check and the review status green over code nothing built - the shape of a consumer's broken default branch, two pull requests verified alone on the same base. A skipped job built nothing either, so only the default branch can say a required check may be skipped; a neutral conclusion is not a pass. The refusal names each check and why. |
| New checks still appearing after five rounds of green | 1 | Something keeps registering workflows; green is not settled. |
| GitHub refuses the merge - the head moved after the checks passed, among other reasons | 1, 3 or 4 | The merge is pinned to the commit that went green; a later push is code no check ran on. An error from `gh` is a refusal only once GitHub says, in two reads that agree, that the pull request is still open or closed - only open is brought up to date and tried again. Merged at the pinned head, it is this merge, and `land` goes on as after any merge, its branch not deleted; merged at another head, or at one that cannot be read, it is 3 under mode B, an `error` incident, and 1 under mode A, which cannot accredit it. A state that cannot be read, or two reads that disagree, is 4 (below): never "nothing merged", and never a second merge. |
| The pull request cannot be brought up to date with its base, or is still behind after three updates | 1 | Only a repository that merges up-to-date branches asks for it; a base moving faster than CI is a race `land` would never win. |
| The pull request is behind its base, and every file it touches is on a `HARNESS_LAND_NO_CI` path, so no check would verify the updated head | 1 | An update makes a new head, and the only thing that verifies a new head is CI. Without one, `land` would merge the base's commits combined with this branch's - a tree neither side's checks ran on. Bring the branch up to date locally, verify that tree, push it, and land again. |
| *(new in 0.31.1)* Under mode B, the base's gate says `docs-only` without saying every path is declared - a gate from before 0.31.1, or any `docs-only - ` line but `docs-only - declared: ...` - and the stamp is not `full` | 1 | A classification `land` cannot rely on fails closed: the full suite is the way out. Under mode B a 0.31.1 gate prints the declared line only when every changed path is on the default branch's `HARNESS_DOCS_ONLY_PATHS`; otherwise its selection is `FULL docs_undeclared`, which needs a `full` stamp like any other `FULL`. |
| Under mode B, after the merge, the commit the pull request landed as cannot be read, or its tree cannot be read, or its tree is not the stamped one; or the pull request is merged at another head than the pinned one; or, run again on a merged pull request, the landed commit contradicts `land`'s acceptance of the merged head - another tree, not on the base - or its tree cannot be read, or, with this checkout's stamp the one accepted, the stamp's base is not in its history (above) | **3**, after merging *(0.31.2; 1 before)* | The merge is pinned to the head, not to the base: without the server's strict rule, a pull request that lands between the check and the merge is combined with this one into a tree nobody verified. Whatever the method, the landed commit has the head's tree exactly when nothing else came in. The merge is done - this is detection, not prevention - so it is no refusal, and its status is its own: 3, which no caller should retry, where 1 is safe to run again - nothing merged, unless its message says what did and that this run cannot accredit it, and a run again reads the state first and never merges a merged pull request. The first line is fixed, `land: LANDED UNVERIFIED: ...`; it names the tree that landed and says to verify the base now; the companion, if any, is not merged. The incident goes to the first channel that takes it: a `norma/landed` commit status on the commit it landed as - `failure` for a tree that is not the verified one, `error` for one that could not be checked -, else a comment on the pull request, else a file under the git common directory, `norma/land-incidents/<owner>-<repo>-<pr>-<utc>.txt`. Every fact - repository, pull request, head, base, landed commit, verified and landed trees - is on stderr whatever happens, and `land` says which channel took it, or that none did. The file is that and nothing more: no index, no reader, not the run register. |
| The companion does not merge cleanly, or GitHub refuses its merge - with its own message, not a guess at why - or it is merged at another head than the pinned one, or at one that cannot be read | 1 | The first pull request is already merged and the message says so, so whoever reads it knows exactly which half is missing. As for the first, an error from `gh` is a refusal only once the companion is still open; merged at the pinned head, it is merged. |
| *(new in 0.31.2)* `gh` answers a merge `land` asked for - the pull request's or, once that one is merged, the companion's - with an error, and the state, read twice a little apart, cannot be read or does not settle | **4**, outcome unknown | GitHub may have merged it or not (owner decision I-1 (e)): 1 says what is known and is safe to run again, 3 says it merged, and neither is true. A run again that read `OPEN` would merge, so whatever reads 4 does not run `land` again blind: it reads the state first. The first line is fixed, `land: MERGE OUTCOME UNKNOWN: could not tell whether <repo>#<pr> merged - ...`, and it says how and what each answer means: `gh pr view <pr> -R <repo> --json state,headRefOid,mergeCommit` - `MERGED`: under mode B, run `land` again, which checks what merged and never merges it again; under mode A, it is this run's pinned merge if its head is the one pinned, which a run again cannot accredit (for the companion: both are merged - this run's pinned merge if its head is the one pinned); `OPEN` or `CLOSED`: it did not merge - a refusal, and `land` may run again (for the companion: merge it by hand - a run again never merges it). Nothing is posted on GitHub: a status or a comment would claim a merge that may not exist, on a GitHub that was not answering; under mode B the acceptance comment already says what was accepted. The facts - repository, pull request, pinned head, base, and the verified tree under mode B - are on stderr. A state that cannot be read **before** any merge is asked for stays 1: that run wrote nothing. |

When more than one exit could apply, the first that ends the run decides, and the
order is fixed: the pull request is merged, and under mode B its tree checked,
before the companion is asked for. A 3 or a 4 on the pull request ends the run with
the companion not merged, and its message says so; a 4 on the companion comes only
after the pull request merged with nothing to report. So 3 and 4 never meet; were a
later path to produce both, 3 - the base holds a tree nobody verified - would stand,
as it already tells whoever reads it never to run `land` again.

Every refusal before the first merge leaves both pull requests as they were. After
a merge, a branch that something still depends on is kept rather than deleted -
not a refusal, the merge stands, but `land` says which pull request holds it.

`land --landing` refuses nothing but extra arguments: whatever it cannot read is
`owner`, said on stderr, because a reader that fails closed is the only kind an
agent about to merge should be handed. It reads the default branch, not the
working tree, so a branch that rewrites the line changes nothing until the owner
merges that change.

`land --landing <pr>` answers the same question for one pull request: `owner`
when the line says so, and under `agent` `owner` again for a pull request the
change makes the owner's, with the reason on stderr - from the same rules `land`
refuses with, so asking first and landing never disagree.

`land --tier <pr>` refuses nothing but these: a missing pull request, extra
arguments or a pull request that is not a number (exit 2); a trusted `config.sh`
that `land` refuses everywhere - a `HARNESS_LAND_METHOD` other than merge, squash
or rebase, a `!` negation in `HARNESS_LAND_NO_CI` or `HARNESS_LAND_OWNER_PATHS`,
an invalid `HARNESS_LAND_REVIEW` or `HARNESS_LAND_FIXED_PATHS`, a
`HARNESS_REVIEW_TIERS` other than `on` or unset, and with it on a
`HARNESS_REVIEW_MAX_ROUNDS` that is not 1 or more (exit 2); and a head commit it
cannot read (exit 1). Otherwise it prints the minimum review tier on stdout and
the reasons on stderr, and a doubt is `deep`. When a norma upgrade lowered the
minimum, it says a merge from a checkout not at the head, or without that norma,
recomputes it as deep, and that `tier=deep` avoids the refusal; `--review` says
the same when it posts a lower tier.

`land` reads `HARNESS_LAND_NO_CI`, `HARNESS_LAND_REQUIRED_CHECKS`, `HARNESS_LAND_SKIPPABLE_CHECKS`, `HARNESS_LAND_OWNER_PATHS`, `HARNESS_LAND_FIXED_PATHS`, `HARNESS_LAND_REVIEW`, `HARNESS_LAND_METHOD`, `HARNESS_CODE_PATHS`, `HARNESS_FULL_PATHS`, `HARNESS_SELECT_PATHS` and the `HARNESS_REVIEW_*` settings the same way, from
`config.sh` on the default branch - the pull request's own `config.sh` is only read
as text, for lists that can raise its minimum tier, never run: a branch that empties its own CI wait with
`HARNESS_LAND_NO_CI="**"` still waits. The default branch's `config.sh` is evaluated
at the root of the working copy `land` runs in, so a `config.sh` that sources
another file by a relative path reads the checkout's copy of that file, not the
default branch's - accepted: section 0 of the 0.29.0 design record keeps `land`'s
read as it was in 0.28.0. With no
default branch known to git, no `config.sh` on it, or one that fails when
evaluated, it says so, names `git remote set-head origin -a` where that is the
cause, and lands with the defaults - every pull request waits for CI, merged with
`merge` - and only the owner may land. That fails closed: a pull request touching
only ignored paths waits for checks that never come and refuses, rather than one
touching code skipping its own, and no agent lands without the review the default
branch may require.

#### Mode B: landing on local evidence

`HARNESS_LAND_VERIFY=local`, read from `config.sh` on the default branch like the
other settings, makes `land` wait for no CI - `HARNESS_LAND_NO_CI` stops mattering
for the wait - and check the evidence itself before the pinned merge. It refuses,
nothing merged, unless:

- the checkout is at the pull request's head and clean - nothing changed or
  untracked outside ignored paths - because the classification below reads the
  working tree;
- `.harness/stamp` there names that head's tree;
- the stamp's base is the tip of the pull request's base branch **now**: `land`
  fetches the base branch and requires the fetched tip, GitHub's `baseRefOid` and
  the stamp's `base=` to be the same commit. A base the head merely contains is not
  enough - a stamp against an older base judged the change with an older policy
  and without what landed since. Verify again on the current base;
- the stamp covers what the **base's** gate requires. `land` takes
  `scripts/harness/verify` from the base commit (`git show`), never the checkout's
  copy, which the branch can edit, and runs it with `--explain` in this checkout,
  from a directory under the ignored `.harness/` two levels below the root, so it
  finds the root and the authority as the gate at `scripts/harness/` would. That
  gate reads `config.sh` and `impact.map` from the authority as always, and treats
  any change under `scripts/harness/` as a mandatory full trigger. Its explanation
  must be against the stamp's base and carry exactly one `selection:` line, read as
  a string: `FULL ...` or `none - ...` (no selector enabled) requires a stamp of
  mode `full`; a list of targets requires `full`, or `changed`/`selected` whose
  `target=` lines include every one of them; `docs-only - declared: ...` accepts
  any mode. A `docs-only` stamp is accepted only there. **Any other `docs-only - `
  line requires `full`** *(0.31.1)*: under mode B the gate prints the declared
  line only when every changed path is on the authority's
  `HARNESS_DOCS_ONLY_PATHS` (below), so a line without it - a base gate from
  before 0.31.1, or one that does not say so - is a classification `land` cannot
  rely on, and it fails closed. A `reused` stamp counts as the run it
  reused - its `evidence_mode=` and its `target=` lines - and a reuse of anything
  but `full`, `changed` or `selected` is refused. An explanation that fails or does
  not parse refuses. `land` never repeats the selection itself.

The base's gate still **sources the checkout's `config.sh`**, and a sourced file
can redefine any function, print a forged `selection:` line and end the run with
`exit_ok` - so the policy that gate applies is the base's only while the branch
cannot change it. What holds that, under `Landing: agent`, is that such a pull
request is the owner's to land (`land --owner`):

- any change under `scripts/harness/` that is not an exact norma upgrade - so
  `config.sh` always; and never an upgrade when the norma installed here is a
  checkout of the same repository, norma landing its own change - is already an owner path whatever `HARNESS_LAND_FIXED_PATHS`
  says (`owner_paths`). With it unchanged, the checkout's `config.sh` is the
  base's byte for byte. The lists that say what needs tests and the impact map
  are the authority's anyway: a branch narrowing its own `HARNESS_CODE_PATHS` is
  still held to the base's;
- a base `config.sh` that does not **stand alone** - evaluated in an empty
  directory, with an empty environment and a fixed PATH, it does not get to the end,
  because it sources or reads a file beside it - makes every pull request the
  owner's under mode B, since that file is the branch's and no path rule names
  it. So does one whose **text** holds a `.`, `source` or `eval` command outside
  a comment line, wherever a word can start: at the top, behind a test such as
  `[ -f x ] && . x`, inside a function body like `harness_select` or
  `harness_test_all`, as `case $1 in a) . x`, `if . x`, `elif . x`, `while . x`,
  `until . x`, `! . x`, `X=1 . x`, `command . x`, `builtin source x`, in backticks,
  after a line continuation - the empty directory never reaches any of those.
  `land` reads that text with a pattern, not a parser: it matches the word
  wherever a word may start, so a false match only leaves the pull request to the
  owner, and a lone `.` on a line, which does nothing, is not matched. `land`
  itself evaluates the base's `config.sh` from an empty directory too, so a file it
  sources by a relative path is never the branch's run inside `land`. Keep the
  whole policy in `config.sh`.

That empty-directory evaluation is not mode B's alone: `land` runs it under mode A
too, so a base `config.sh` that sources a relative file at the top level fails
there as well - `CONF_DOUBT`, and only the owner lands.

What that guarantees: a base `config.sh` with no `.`, `source` or `eval` anywhere a
word starts, evaluated from an empty directory, runs no file of the branch's in
`land` or in the base gate's classification. Its limits: a branch file run another
way - `sh ./x`, `exec sh x`, `$(cat x)`, a command or a `harness_select` that runs
a branch script - is not detected, and is protected only when its path is an owner,
full or select path (`HARNESS_LAND_OWNER_PATHS`, `HARNESS_FULL_PATHS`,
`HARNESS_SELECT_PATHS`); the stamp stays self-attested (D9, below); and the
server-side strict rule with no bypass actors is a precondition `land` does not
check.

What the branch's tests themselves run - a test file, `package.json`'s `test`
script - stays the branch's: the stamp says the suite passed, not that it is as
strong as before. That is the review's to see, not `land`'s.

A pull request behind its base is refused, never updated: bring it up to date
locally, verify, push, land again. Mode B **requires the server-side strict rule**
on the base branch - require branches to be up to date before merging - because
the check above holds at the moment `land` reads the base: without the rule,
whatever lands on the base between that read and the merge is merged in, combined
with this head, unverified. The rule must have **no bypass actors**: anyone who can merge past it
can land a head nobody verified against the base it lands on. `land` does not read
the rule - its automated check is deferred (see the proposal's server-side
preconditions), and a private repository on GitHub's free plan cannot have one at
all (the rules API answers 403). What `land` checks instead is the outcome: after
the merge, the commit the pull request landed as must carry the stamped tree, and
when something landed in between it does not - `land` exits 3 *(0.31.2; 1 before)*,
naming the tree that landed, saying to verify the base, and recording the incident
(the refusal table above says where). That detects the race; it does not prevent
it. Run again on a pull request already merged - an answer that never came, a run
killed after the merge - `land` merges nothing, and holds the merge to the
acceptance comment below, not to the `config.sh` the merge may have changed: 0 only
when the merged head, that comment and the landed commit all match the stamp in
the checkout - and 1 then if a companion is not merged, which it never merges on a
run again; 3 when the landed commit contradicts the acceptance, from any checkout;
1, posting nothing, when this checkout only lacks the evidence to accredit it (the
refusal table above says what it checks). A merge whose outcome `gh` left unknown
is 4: read the state before running it again.
Before merging, `land` prints `accepted on local evidence: stamp tree <t>, mode <m>,
run <id>` and posts it as a comment on the pull request, with the head; a comment
that cannot be posted refuses. It is what a run again reads back. Self-attested (D9): the
stamp is a local file, and nothing on the server checks it until
`norma/accept/<base>` exists (docs/proposals/0.30.0-evidence-based-integration.md).
Unset or `ci`, `land` is unchanged.

Soften none of these without reading the reason and replacing it with something
stronger.
