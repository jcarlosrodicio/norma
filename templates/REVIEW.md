# Review decisions

What `.agents/skills/adversarial-review/SKILL.md` needs to know about this project
and cannot read anywhere else. Decisions only: how to review is the skill's, and
it arrives with every `norma upgrade`. This file is the project's - `norma` writes
it once and never touches it again. `.agents/skills/harness-setup/SKILL.md`
interviews for it, and `norma doctor` warns while a `TODO(harness)` remains.

The review reads the default branch's copy. A change that edits this file can add
to what blocks; what it removes or relaxes applies only once it has merged.

## What blocks here

- **A lowered guarantee**: a test made easier, a checker silenced, a threshold
  moved, a gate or a suite made smaller - unless the change says why and quotes
  the requirement behind it. Keep this line.
- TODO(harness): the failure classes that block in this project, one line each
  with what breaks - a migration that cannot run twice, a field clients read
  dropped from a response, money held as a float.

## Already checked by a machine - do not report it again

The gates in `harness_gates` (`scripts/harness/config.sh`) and the CI workflow.
TODO(harness): what they catch, one line each - types, lint, formatting,
dependency boundaries - so the review does not repeat their findings.

## Noise

TODO(harness): what looks wrong here and is not - a pattern used on purpose, a
warning accepted - each with its reason.

## Generated or ignored paths

TODO(harness): paths whose content is machine output or not this project's -
generated clients, snapshots, vendored code. The review skips them, naming this
file as the reason.

## Review tiers

Whether tiers are on, and which paths are reviewed deep or quick, is in
`scripts/harness/config.sh`: `HARNESS_REVIEW_TIERS`, `HARNESS_REVIEW_DEEP_PATHS`,
`HARNESS_REVIEW_QUICK_PATHS`, and `HARNESS_LAND_OWNER_PATHS`, which are deep too.
Change them there, not here.

## What the owner wants to see

TODO(harness): what every review report must say for this project - a risk named,
a screen shown, a migration's rollback stated.
