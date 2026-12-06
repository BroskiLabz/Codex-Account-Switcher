# Learnings

- A mock same-turn new-chat success does not establish existing-chat resume, Desktop startup, cloud host behavior, token rotation, or live account portability.
- Do not rename a persisted chat's provider or rewrite its history to hide the incompatibility.
- Do not handle a cancelled/expired credential mutation as an ordinary recoverable read failure.
- Tests must exercise natural process exit with input still open; forcibly terminating the wrapper masks its shutdown bug.
- Do not use workspace ID alone as person identity.
