# Review decisions

What this project decided about reviewing its changes. How to review is in
`.agents/skills/adversarial-review/SKILL.md`, not here; this file holds only what
that skill cannot know about this project. Fill every `TODO(harness)` -
`.agents/skills/harness-setup/SKILL.md` asks for each one.

## What blocks here

- **A lowered guarantee**: a test made easier, a checker silenced, a threshold
  moved, a gate or a suite made smaller. Keep this line.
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

Whether tiers are on, and which paths are reviewed deep or quick, is set in
`scripts/harness/config.sh`, not here.

## What the owner wants to see

TODO(harness): what every review report must say for this project - a risk named,
a screen shown, a migration's rollback stated.
