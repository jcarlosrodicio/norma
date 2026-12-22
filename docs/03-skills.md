# 03 · Skills

`skills/` is the canonical library. It is vendored into every project as real
directories under `.agents/skills/`, exposed to Claude Code through
repository-relative symlinks in `.claude/skills/`, and referenced everywhere **by
path** so any agent can follow it without a skill system of its own.

## The library

| Skill | What it is for |
|---|---|
| `run-task` | The whole loop in one procedure, and the single entry point. References every stage by file path, classifies a failure before retrying it, opens the run context on the branch stage and closes it with the change, and marks the three stops. It owns the order of the stages and the stops, not the rules of each stage: where a rule has an owner - the gate's contract, the run context, the review, the landing - it says which file and when to read it, instead of a copy that drifts. |
| `auto-run-task` | The same loop with nobody watching: it replaces each of the three stops with a decision it records, and ends at an open pull request. A delta over `run-task`, not a copy of it. |
| `harness-setup` | The interview that fills what `install` cannot infer. Detects first, asks in six rounds, never invents a decision. The sixth round is for the review's decisions in `REVIEW.md`. |
| `enrich-task` | Turns a vague request or a roadmap line into an implementable specification, ending in the open questions the request left ambiguous - each with the answer it would take - and the assumptions it made, marked by where they came from. |
| `architecture-guidelines` | The shared architectural criteria - `references/backend.md` and `references/frontend.md` - plus the precedence order. A project's adoption map narrows it. Its "Which tests to write" sits in the skill itself, not in a reference, so no adoption map drops it: search first, one test per rule at the cheapest layer, in the owning module's file, the guarantees that are always kept, a regression test seen failing once - with the break checked to have taken - and the ways a test passes while the behaviour is broken. A project's own test policy in `AGENTS.md` wins over it. |
| `runtime-verification` | The procedure behind step 5 of the loop: decide whether the change has a surface, exercise the happy path and the failure path, capture the evidence the surface actually needs, and report what it does **not** cover. Ends by recording a surface and one of three verdicts against the run. norma owns the method; the project owns the commands. |
| `adversarial-review` | An independent pass that assumes the work is wrong. Zero trust, attack rather than admire, every finding with a file and a line. Accounts for every file in the diff, fact-checks its own findings before reporting them, treats a bar lowered to get to green - a test made easier, a checker silenced - as blocking unless the change justifies it, starting from the list `verify --floor` prints. Reports a test that only re-proves an existing one as should fix. Attacks a test that cannot fail for the reason it names, and blocks when it is the only proof of a fix. Lists the decisions the change took that nobody asked for - sound, unsound or the human's, least confident first - and reads an empty list on real work as not having looked. Reviews later rounds on their diff alone, names a finding's class so one round fixes every instance, stops after three rounds that still block, and reports a defect the change did not write as pre-existing, never blocking. It judges the author's answers to its findings instead of taking them, and counts as unresolved every blocking or should-fix finding no round has closed. It also owns the author's side of the loop - every finding answered as fixed, disputed with evidence or deferred, never a blocking one, and the change's size measured across the rounds, because a review loop grows a change one cheap-looking fix at a time - and the rule that no count is recorded or posted that a review did not produce. It records its coverage, its counts and its verdict against the run - the findings themselves stay in a dated report that travels with the change, because the session that applies them is often another one. It reads the project's decisions from `REVIEW.md` when there is one - the default branch's copy, which can add to what blocks and never remove from it, and which it reports as unread rather than absent when `origin/HEAD` does not resolve - and scales by tier: quick is one focused pass on regressions, requirements and the floor; standard is all of the above; deep adds `code-auditing`. At every tier: no style, nothing a tool already reports, no hypothesis without a `file:line` and a scenario, a speculative refactor never blocking, and a lowered guarantee - a gate, a suite or a threshold made weaker - blocking whatever the justification, which only makes it the owner's call. `references/evals.md` says how to measure it - replayed cases and clean controls - and asks first whether a deterministic check could catch the class instead. |
| `code-auditing` | The security pass - OWASP Top 10, NIST - for changes touching credentials, permissions, payments or personal data. |
| `update-docs` | Mandatory before delivery. Documentation that lags the code poisons every later session - the roadmap phase included, which is the update no diff points at. |
| `commit` | Atomic commits, explicit paths, message written from the actual diff. Never `git add -A`. A pull request opens with the problem in plain sentences, and every comment an agent posts says an agent wrote it - never starting `Owner review`, the owner's line that `land` honours. |
| `using-git-worktrees` | Isolated workspaces when work must not disturb the current tree. |
| `start-project` | The interview that turns "I want to build X" into documents, a roadmap of phases and an installed harness. **Not vendored** - see below. |
| `writing-skills` | How to write a skill. Third-party; the source of `render-graphs.js` and the reason linters must exclude `.agents`. |

Twelve vendored, plus one that is not. That is the ceiling, and it has moved
once - which is worth saying here rather than quietly editing a number. The
workshop this harness came from is explicit about the danger: thirty skills and
seventeen agents is a symptom, not a feature. A skill earns its place by being
invoked, not by existing.

`runtime-verification` earned it on exactly that test. It is invoked by every
task that changes behaviour - more often than `code-auditing`, vendored since the
start - and before it existed, the stage it covers was the only stage of the loop
with no procedure of its own. `run-task` spent one line on it and everything else
lived in `docs/harness/mandatory-steps.md`, which the **project** owns. A
procedure kept there never receives an upgrade, so each consumer drifted its own
way and no improvement could reach any of them. The split it introduces is the
one the gate already makes: norma owns the method, the project owns the commands.
The migration checks moved out of the template for that reason, and the template
keeps its `TODO(harness)` markers, which are the commands.

## The autonomous variant is a delta, not a copy

`auto-run-task` runs the same eight stages as `run-task` and says so instead of
restating them: it names the stage, points at `run-task` for its content, and
describes only what changes. Copying the stages would have produced a second
version of the loop that drifts from the first the moment either is edited - the
same reason this repository symlinks its own skills instead of vendoring them into
itself.

What it does own, because `run-task` has no equivalent, is the part that makes an
unsupervised run reviewable:

- **The decision contract.** What the agent may settle by itself - anything
  reversible and inside the phase - and the seven reasons it must stop anyway.
  Crisp on both sides on purpose: a vague list produces either an agent that asks
  about everything, which is useless, or one that asks about nothing, which is
  dangerous.
- **The terms of the run**, before the first edit: a plan of one or two sentences,
  that nobody will answer questions, what the pull request is judged on, and a
  target of about 90 minutes. The figure is a judgement, not a measurement: an hour
  for the work, the target Anthropic suggests for long tasks with Opus 5.6, plus
  half of one for the review and its fixes. It is a target and not a limit because
  the same advice warns that some runs stopped before they were finished.
- **The hard limits.** Never `--no-verify`, never edit the gate or the hook to
  pass, never silence a failing test, never force-push, never deploy, publish or
  touch a credential, and never merge except through `scripts/harness/land` when
  the project's `Landing:` line says `agent`. The one about the failing test is the load-bearing
  one: with nobody watching, *make it green* is the dominant failure mode, and
  every other rule is downstream of refusing it.
- **The autonomy log** - `openspec/changes/<change>/reports/autonomy.md`, linked
  from the pull request. Every question enriching raised and the answer the agent
  chose, the plan self-review, every rule bent, every retry, everything deferred.
  This is the whole compensation for the removed stops: the human stops deciding
  three times before the code and decides once after it, and they can only do that
  if the decisions are written down.

The three stops become: triage the open questions instead of asking them, review
the plan against the roadmap instead of showing it, and deliver to a pull request
instead of handing over. The end of the run is the pull request, never a merge -
taking that away would leave the human with no review point at all, which is the
one thing this mode cannot afford. **The one exception is the owner's, never the
run's:** a project whose loop says `Landing: agent` has moved that review point
after the merge, standing, and then the run lands its pull request with
`scripts/harness/land` - two attempts at the same failure, then it stops at the
pull request like any other run. `run-task` follows the same line once its user
approves a pull request, and `harness-setup` asks the question, proposing
`owner`.

## The one skill that is not vendored

`start-project` runs **before the project exists**: there is no repository, no
`.agents/`, and nothing to vendor into. It is reached through the installation
instead - `$(norma home)/skills/start-project/SKILL.md` - which is what
`norma home` is for, and what `norma start` writes into the empty directory so the
human never has to type it.

Leaving it out of `VENDORED_SKILLS` is a decision, not an oversight, and the test
suite asserts that `install` does not ship it. Once it has finished, the project
has a roadmap and a harness, and the skill that matters from then on is
`run-task`. A copy of the founding interview sitting in `.agents/skills/` would
only be one more thing an agent can misfire on.

It is written as a **conversation with a checklist behind it**, not as rounds: what
is fixed is what it must end up knowing before a phase table can exist, and the
route there belongs to the human. That is also why it names no agent - a shell and
the ability to write files is all it assumes.

It ends by installing the harness and handing over to `harness-setup`, carrying
the answers it already has, and it makes the founding commit the way
[`02-flows.md`](02-flows.md) describes. The two must not re-interview the human:
the design conversation and the roadmap it builds already settle the stack, its
commands, the branch and phase conventions and where the tests live - which is
most of rounds 1 and 2 of `harness-setup`. (This paragraph used to name "rounds 3
and 4 of `start-project`", contradicting the one above it: that skill has no
rounds, and never had.)

## The description field is the whole trigger

The `description` in the frontmatter is the only thing a model reads when deciding
whether to fire a skill. Write it as **when to use this**, not what it contains:
the conditions, the phrasings a user would actually type, and the boundary against
neighbouring skills. `writing-skills/SKILL.md` covers this properly - read it
before adding or renaming anything.

The frontmatter itself follows the
[Agent Skills specification](https://agentskills.io/specification), which allows
six top-level fields: `name`, `description`, `license`, `compatibility`,
`metadata` and `allowed-tools`. Anything else - a skill's own `version`, an
`author` - goes under `metadata` as a string, so `version: "1.0.0"` is quoted.
Nothing in `bin/` or `core/` reads those values. The reference validator
(`uvx --from skills-ref agentskills validate skills/<name>`) rejects any other
top-level field, and `test/run.sh` checks the same list for every skill.

## Adding or changing a skill

1. Write or edit it under `skills/<name>/SKILL.md`.
2. If it is a new skill, add its directory name to `VENDORED_SKILLS` in
   `bin/norma`. Nothing installs it otherwise, and the count check in `doctor`
   reads the same list. Leaving it out is legitimate only for a skill that runs
   outside a project at all - `start-project` is the only one so far - and then
   say so in this document, because otherwise it reads as a missing line.
3. Reference other instructions **by path** (`.agents/skills/<name>/SKILL.md`),
   never by an agent's shortcut or a tool only some machines have. A path is what
   makes it portable. A rule that another file owns gets a pointer, not a copy,
   and the pointer says when to read the target: *before posting the verdict,
   read "Output" in `.agents/skills/adversarial-review/SKILL.md`*. A section is
   named in double quotes before ` in ` and the path - the form `test/run.sh`
   checks resolves to a heading of that file.
4. Bump `VERSION` - skills are vendored content.
5. `test/run.sh`. The installer test asserts that `run-task` and `harness-setup`
   land as real files; extend it if the new skill deserves the same guarantee.

Third-party skills - `writing-skills`, `code-auditing`, `using-git-worktrees` -
came from outside, and [`NOTICE.md`](../NOTICE.md) says where from. Keep local
edits minimal and confined to statements that would otherwise be wrong inside a
vendored copy, such as where skills live.
