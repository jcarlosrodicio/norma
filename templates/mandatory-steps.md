# Harness: mandatory steps

Non-negotiable steps for every implementation task in this repository. When a task
list is created or updated, these steps must appear in it, in this order, and the
agent must execute them itself. Never ask the human to run the tests.

Read `AGENTS.md` first - it is the index for architecture, constraints and commands.

Architecture criteria: [`architecture-rules.md`](architecture-rules.md) is this
project's adoption map over the shared reference in
`.agents/skills/architecture-guidelines/`. This repository's own architecture
documents win over both.

> TODO(harness): this file was generated from a template. Replace every TODO with
> what is true for this repository, and delete this note. A generic loop that does
> not name your real commands, layers and conventions is a loop nobody follows.
>
> An agent can do this with you: point it at
> `.agents/skills/harness-setup/SKILL.md` (in Claude Code, `/harness-setup`). It
> reads the repository first and only asks what it cannot infer.

## Step 0 - Feature branch (always first)

Create and switch to a branch before any edit. TODO(harness): state the naming
convention (for example `phase-NN-<slug>`). Never work directly on the default
branch.

Then open the run context, which ties the sessions of this task together; step 8
closes it:

```
scripts/harness/run start <the branch slug>
```

It is idempotent on the same branch, and **refuses** while a run from another
branch is still open: close that one first. What a run is, is in the header of
`scripts/harness/run`.

## Step 1 - Plan before code

The task list must exist and be reviewed before implementation starts. Keep entries
small and mark them as completed as you go - that file is the persistent state that
lets an interrupted session resume. TODO(harness): say where the roadmap lives and
how to confirm the work belongs to the current phase.

## Step 2 - Tests first

Write or update the failing test before the implementation. TODO(harness): list
where tests live per layer, and which runner each one uses.

## Step 3 - Implement

TODO(harness): the layer boundaries of this repository, and what may not depend on
what. Say which tool enforces them, if any.

Conform to [`architecture-rules.md`](architecture-rules.md), and imitate the
canonical example: copy the structure and names of the existing reference
implementation of the pattern instead of inventing one. A deliberate deviation is
stated in the report; a silent one is a defect.

## Step 4 - Verification gate (MANDATORY, agent executes)

One command, whatever agent you are:

```
scripts/harness/verify <test target> [more targets...]
scripts/harness/verify --full        # only for cross-cutting changes, and the harness itself
scripts/harness/verify --docs-only   # the change touches nothing that needs tests
scripts/harness/verify --changed     # only once config.sh defines harness_select: it picks the targets
scripts/harness/verify --reuse       # only inert paths changed since the last verification: gates, no tests
```

It runs the static gates declared in `scripts/harness/config.sh`, then the tests you
named, and records the result in `.harness/stamp`, naming the tree it verified. It
**refuses to run without a test target**, because naming the tests you selected is
part of the step - a reviewer must be able to tell whether you picked the right subset.

`--docs-only` exists because a change that touches no code cannot name the tests
involved in it, which would leave documentation unable to pass the gate at all. It
runs the static gates and **refuses the moment it sees a path that needs tests** -
code, or the harness, the hook, `config.sh` and what `HARNESS_FULL_PATHS` and
`HARNESS_SELECT_PATHS` list, which need `--full` - so it cannot be used to skip
tests. It judges the *staged* change when something is staged - so a documentation
commit is still possible in a tree that carries unrelated work in progress - and the
pre-commit hook refuses code committed against a docs-only stamp, so the narrower
scope is not a way in. When `land` takes local evidence (`HARNESS_LAND_VERIFY=local`)
it also refuses any path of the whole change, staged or not, that the default
branch's `HARNESS_DOCS_ONLY_PATHS` does not declare - with no list, every one.

`--changed` and `--reuse` are switched on only by the default branch's `config.sh`,
never by the change being verified. Where it defines `harness_select`,
`scripts/harness/verify --changed` lets the project's selector pick the targets, and
a named run adds what the selector requires to what you named. Where it declares
`HARNESS_REUSE_INERT_PATHS`, a change that only touched those paths since the last
verification - a report, a summary - re-stamps with `scripts/harness/verify
--reuse`: the gates run, the tests do not. Anything else it refuses, naming what to
run instead; run that.

Run **only the tests involved in this task**, not the whole suite. The full suite
runs in CI on the pull request; repeating it locally on every task wastes time and
tokens for no new information. Involved means: the tests for the code you changed,
the tests for its direct callers, and any test that asserts a contract or invariant
you touched.

**That last clause is where selections go wrong**, because those tests do not import
your code and grep will not lead you to them. Concretely: adding a database
migration involves the test that enumerates the schema's tables and counts the
migrations; changing a published contract involves its snapshot test; adding a file
anywhere involves the guardrails that scan the whole tree for forbidden patterns.
Name them even though nothing in your diff mentions them - otherwise CI finds them
for you, which is the expensive way to learn it. When in doubt about a specific test, run it - the rule trims the suite,
it does not trim coverage of the change. `--full` is for genuinely cross-cutting
changes only, and you justify it in the report.

Record what you selected, why, and the passed/failed/skipped counts. Zero new static
findings: fix them, do not annotate them away.

This gate is not advisory. `.githooks/pre-commit` refuses the commit when the stamp
is missing, was made on another branch, or does not hold the content being
committed - edited after verifying, staged by hunks - or when you are on the default
branch, so it holds for every agent and for you. A commit of some of the verified
files is accepted: the content was verified, though that combination of files was
not, and the pull request's CI verifies the final head. After a fresh clone,
restore it with `git config core.hooksPath .githooks`.

## Step 5 - Runtime verification (MANDATORY when behaviour changed)

Unit tests do not prove the thing works. The procedure is
[`.agents/skills/runtime-verification/SKILL.md`](../../.agents/skills/runtime-verification/SKILL.md):
it decides whether the change has a surface at all, exercises the happy path and
the failure path, and says in the report what it did **not** cover. Follow it
rather than restating it here - it is maintained upstream and arrives with every
upgrade.

What this file owns is the part no installer can know: **the commands**.

TODO(harness): how this project is exercised for real - the command that boots
it, the URL or the screen, the account or fixture to use, and how you see the
effect (the log, the row, the response). The skill looks here first; leaving this
marker in place means every run has to rediscover it.

### When the change migrates a data store (MANDATORY, no exceptions)

TODO(harness): if this project migrates a data store, the real commands for the
three checks the skill requires - bring the engine up, apply the migration twice,
and apply it to a store that already has data. If it has no migrated store, say
so here and why, so nobody goes looking.

## Step 6 - Report

Write the verification report into the change folder: commands executed, results,
what was verified by hand, and what was left uncovered.

The skills for steps 5 and 7 also record a machine-readable event each, in
addition to their reports and never instead of them.

## Step 7 - Adversarial review (MANDATORY)

Follow `.agents/skills/adversarial-review/SKILL.md`, preferably in a fresh session
and on a different model from the one that wrote the code. TODO(harness): name the
areas that also require `.agents/skills/code-auditing/SKILL.md` - authentication,
credentials, payments, personal data.

The review writes its report into the change folder, dated, beside the verification
report of step 6. A fresh session is the point of this step, and a fresh session
ends: whatever only exists in its terminal is gone for whoever applies the fixes.

## Step 8 - Update documentation and close the change (MANDATORY, before delivery)

Follow `.agents/skills/update-docs/SKILL.md`. TODO(harness): which documents own
which topic, and where a new decision has to be registered.

Then close the change, in **this** branch. Both halves travel in the same pull
request as the code, because neither needs it merged to be true:

1. **Close the phase where the roadmap describes it.** TODO(harness): name the
   roadmap document and how a phase is marked done here. This is the update the
   diff cannot lead you to - nothing in the code mentions the roadmap - so it is
   the one that gets forgotten, and a phase left open after it shipped is how the
   next session builds it twice.
2. **Archive the OpenSpec change**, following
   `.agents/skills/openspec-archive-change/SKILL.md`: it syncs the delta specs into
   `openspec/specs/` and moves the change folder under `openspec/changes/archive/`.
   Ordinary file operations, both of them.

3. **Close the run**, after the archive, straight into its final path:

   ```
   scripts/harness/run close openspec/changes/archive/<date>-<change>/reports/norma-run.json
   ```

   After the archive, not before - closing first means the archive moves the
   summary and every link to it points at a path that no longer exists.
   TODO(harness): if this project keeps its reports somewhere other than an OpenSpec
   change folder, say where - and if it has no OpenSpec at all, say that
   `scripts/harness/run close` with no argument prints the summary for the report.

**Then run step 4 again.** Archiving rewrites and moves files and closing the run
writes one, so the stamped tree no longer holds what is committed and the hook will
refuse the commit - correctly, because it cannot tell either of them from a code edit.

Leaving either half for after the merge costs a second branch, a second review and
a second gate run, and leaves the default branch carrying code whose specs were
never applied. If the change genuinely cannot be archived yet, say so in the report
and name what blocks it.

## Step 9 - Stop

Do not commit, push, open a pull request, publish or deploy. The loop ends here and
the human reviews. Only after explicit approval, follow
`.agents/skills/commit/SKILL.md`.

**One exception, and only when the human asked for it explicitly.** A phase handed
over to run unsupervised follows `.agents/skills/auto-run-task/SKILL.md`, and that
loop ends at an **open pull request** instead: the human's review point moves from
before the commit to the pull request itself. Nothing above this step relaxes - the
gate, the tests, the runtime verification, the adversarial review and the
documentation are exactly the same, and that procedure additionally requires every
decision taken without asking to be written down and linked from the pull request.
Deploying and publishing stay with the human in both modes; merging follows
*Landing* below.

### Landing

Landing: owner

Who merges a pull request once its CI is green. The line above - the first one
under this heading - is read by `scripts/harness/land --landing`, never by eye, and
from the default branch, never from the branch being merged: exactly
`Landing: agent` is `agent`; anything else - another word or case, a comment after
it - is `owner`. Changing it is the owner's decision, merged like any other change;
`harness-setup` asks.

- **`Landing: owner`** - the owner merges, with `scripts/harness/land <pr> [<owner>/<repo>#<n>]`:
  it waits for CI, merges exactly the commit that went green, then the companion
  pull request in another repository, if there is one. An agent never runs it, and
  its hand-over ends with that command ready to paste.
- **`Landing: agent`** - the owner's standing decision that the agent which opened a pull
  request lands it with that same command once it is open, and stays with it until
  it exits - in the background only where the agent is woken when it ends, because
  a turn that ends while `land` runs hands its outcome to nobody.
  When `land` stops with 1, nothing is merged unless its message says what is, or
  that it could not tell - and running it again is safe: it reads the pull request's
  state first and never merges a merged one. A red CI is classified and handled as
  `auto-run-task` says, a conflict is resolved by bringing the base branch into the
  branch, running the gate again and pushing, and then `land` runs again. Two
  attempts at the same failure, as for any fix; after that the pull request stays
  open and the hand-over says why. Exit 3 is the exception: `land` merged, and the
  base holds a tree nobody verified, or one it could not check - never run it again;
  the base is verified and the owner told at once. Exit 4: `land` asked GitHub to
  merge and could not tell whether it did - never run it again blind: read the
  state as its message says; `MERGED`, under mode B run it again, which checks the
  merge and never merges twice - under mode A the head the message names tells
  whether it is this merge, and the owner is told; `OPEN` or `CLOSED`, nothing merged, as for exit 1. Never `--admin`, never a
  force-push, never a merge around `land`. The owner keeps one pull request open by saying so for that
  task, and then it is `owner` for that one. Even under `agent`, the change can
  make a pull request the owner's: one that touches the harness itself
  (`scripts/harness/`, `.githooks/`, `docs/harness/`, `.github/workflows/`), what
  an agent is told or may reach (`.agents/`, `.claude/`, any `AGENTS.md` or
  `CLAUDE.md`, `.mcp.json` and the other agents' settings) or a path in
  `HARNESS_LAND_OWNER_PATHS`, or whose floor
  guard finds the bar lowered. The owner takes any one back by commenting on it
  with a first line that starts `Owner review`, whatever the verdict - a comment
  never grants a merge. `land --landing <pr>` says so, `land` refuses it,
  and the owner lands it with `scripts/harness/land --owner <pr>`. With
  `HARNESS_LAND_FIXED_PATHS=agent` in `scripts/harness/config.sh` the owner hands
  the harness's paths and the agents' files to the agent too, but for
  `scripts/harness/` and `.github/workflows/`, and with `HARNESS_LAND_FIXED_PATHS=all`
  the workflows too; the rest still holds. A `norma upgrade` whose files under
  `scripts/harness/` are byte for byte the norma installed on that machine is
  never the owner's for touching them.

Either way, with `HARNESS_LAND_REVIEW=required` in `scripts/harness/config.sh`,
`land` merges only a head carrying a passing review verdict - the commit status
`norma/review`, posted with `scripts/harness/land --review <pr> blocking=<n>
unresolved=<n>` from a checkout at that head - a verdict the review reports, tied
to that commit. A push after it needs a new review. With `HARNESS_REVIEW_TIERS=on`
the verdict also names `tier=<deep|standard|quick>`, no lower than
`scripts/harness/land --tier <pr>` prints.

Either way, `land` needs the paths CI ignores in `HARNESS_LAND_NO_CI`
(`scripts/harness/config.sh`) when the workflow has a `paths-ignore`: without them a
pull request that touches only those paths waits for checks that never come.
