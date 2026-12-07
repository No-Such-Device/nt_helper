# Workflow changes

`workflows/ci.yml` validates PRs, main pushes, and manual dispatch with
read-only permissions: a four-shard `test` matrix on hosted Ubuntu, then an
always-running `CI success` aggregate on the existing self-hosted Linux route.
The aggregate must fail unless every shard succeeds; failed, skipped, or
cancelled shards must never produce a green aggregate. Every shard generates
ignored Dart outputs; shard 0 alone runs the script unit tests and analysis.
`scripts/ci_test_timing.py` splits the default suite by whole test file (each
file runs in exactly one shard; Flutter's own `--total-shards` splits test cases
inside files and is not used), then enforces the per-file time budget in
`test/time_budget.json` on every run. Use the Flutter action's SDK/pub download
caches with OS, architecture, Flutter version, and lockfile-aware keys; never
cache successful checks or generated build output.
Keep pub get, code generation, analysis, and tests unconditional on cache hits.

Use PR events (including forks) and pushes to main, avoiding a duplicate branch
push run for each open PR. Cancel superseded PR validation by PR number; isolate
main/manual groups by event and commit, without in-progress cancellation. Run
analysis once, in shard 0, and keep `fail-fast: false` so every shard reports.
Do not add test tiers or tag filters: every shard runs its full share of the
default suite. Timing artifacts stay main-push only, one per shard.

Normal CI must not build platform binaries. Binary builds belong exclusively in
`workflows/tag-build.yml`, triggered by version tags or explicit release-workflow
dispatch. Read that workflow before changing release routing or prerequisites.
Preserve its platform jobs, runner labels, signing, store uploads, release
publication, and installer packaging. Do not add hosted build fallbacks.

Validate workflow edits with `actionlint .github/workflows/ci.yml` and
`git diff --check`; inspect trigger and aggregate behavior and the exact-head run
after pushing. YAML is not branch protection: report required-check configuration
separately (see `docs/developer-feedback.md`). Keep PR code away from signing
credentials and privileged events such as `pull_request_target`.
