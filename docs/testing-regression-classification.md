# Regression-test classification

The test suite uses the `regression` tag for tests that protect a distinct
regression, explicit bug fix, wire/protocol contract, migration, persistence
boundary, race or concurrency issue, platform-specific failure,
accessibility/layout requirement, or another behavior with a credible
recurrence risk.

Tests without this tag are behavior tests: they primarily demonstrate routine
current behavior, construction, existence, simple mapping, or a generic happy
path.

Classification used the Substrate `buildability-classifier` on complete
individual test invocations. A test was tagged when the classifier's
regression probability was at least **0.70**. That historical threshold favored
precision. Advisory scores were supplemented by source review: wire, race,
persistence, migration, accessibility, layout, and platform-specific tests were
tagged when their source showed a distinct failure mode, including below-cutoff
cases.

The tag records historical classification, not current test selection. The
current CI command runs the complete default suite (`flutter test --no-pub`).

The extraction helper used for source-grounded classification is
`tool/extract_dart_tests.py`.
