# Coordination rules

- Principal owns `.agent/` shared state, task scheduling, interface arbitration, integration, and final acceptance.
- Runtime worker owns Python bridge, Swift runtime transport, Python tests/native experiments, and the bridge contract artifact.
- Core worker owns SwitcherCore and its Swift regression tests.
- App worker owns macOS UI/launcher, app tests, packaging/release scripts, CI, and user documentation; excludes runtime transport/bridge files.
- Each worker uses its assigned worktree and branch. Other workers are present: never revert their changes. No force pushes, production account changes, or live Desktop termination.
- Consult GOAL, MEMORY, DECISIONS, and the relevant task before work. Do not repeat failed approaches without a changed hypothesis.
- Send interface proposals before implementing breaking cross-owner changes. Keep public interfaces minimal; back the Swift/Python boundary with a small versioned contract fixture/schema and cross-language integration checks.
- Each handoff lists commit, modified files, tests, evidence, remaining concerns, and next action. Independent verification is required before integration is accepted.
- Follow installed codebase-memory skill for structural exploration, including exact-path coverage checks and direct reads for reported parse gaps.
- Apply ECC team-agent-orchestration, contract-first, security-review, and verification-loop where relevant. No new orchestration framework or speculative abstractions.
- Worker retries: at most two identical failing attempts; change hypothesis or escalate. Avoid redundant full builds/tests; coordinate CPU-heavy Swift builds.
