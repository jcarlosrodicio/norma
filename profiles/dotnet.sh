# Stack adapter for scripts/harness/verify. This is the ONE file per project that
# the harness does not own: edit it freely, it is never overwritten by an upgrade.
#
# Contract:
#   HARNESS_CODE_PATHS      space-separated paths that hold code - a top-level
#                           directory, or a single file at the root. A
#                           --docs-only run refuses the moment it sees a change
#                           under one of them.
#   harness_gates()         static gates. Fast, and they must fail loudly.
#   harness_test_selected()  run ONLY the targets passed as "$@".
#   harness_test_all()      the full suite (--full, for cross-cutting changes).
#
# Optional - a selector, so `verify --changed` computes the targets itself:
#   harness_select()        reads the change set on stdin (`verify --files`
#                           prints it) and prints the targets it needs, one per
#                           line, or `FULL <reason>`. It takes effect once it is
#                           on the default branch.
#   HARNESS_FULL_PATHS      patterns, GitHub syntax: a change matching one runs
#                           the full suite, and --docs-only refuses it.
#   HARNESS_SELECT_PATHS    patterns: the files harness_select depends on beyond
#                           this one - same treatment.
# Keep each list on one line, double-quoted: the hook reads it with sed rather
# than sourcing this file.
#
# Use `run` for every command: it executes it and hands back its exit status,
# which is what the gate decides on. Filtering the output here is fine; changing
# the status is not, and a wrapper that swallowed one is why this is spelled out.

HARNESS_CODE_PATHS="src tests"

# What a selection cannot see past - dependencies, toolchain pins, runner
# configuration: a change here runs the full suite, and --docs-only refuses it.
# A start for this stack, not a complete list: add whatever else your tests read
# outside HARNESS_CODE_PATHS. A pattern that matches nothing costs nothing.
HARNESS_FULL_PATHS="**/*.sln **/*.slnx **/*.slnf **/*.csproj **/*.fsproj **/Directory.Build.props **/Directory.Build.targets Directory.Packages.props global.json NuGet.config **/packages.lock.json .config/dotnet-tools.json"

# `dotnet test --filter` can exit 0 when the filter matches no test: a wrong target
# passes silently. A harness_select here must answer targets that exist, and
# `FULL unknown:<path>` for what it cannot map.

harness_gates() {
  echo "harness: static gates"
  run dotnet format --verify-no-changes
  run dotnet build --nologo -warnaserror
}

# dotnet test filters by expression, not by path: --filter FullyQualifiedName~X.
harness_test_selected() { for t in "$@"; do run dotnet test --nologo --filter "$t"; done; }
harness_test_all() { run dotnet test --nologo; }
