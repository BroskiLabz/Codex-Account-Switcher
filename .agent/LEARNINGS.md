# Learnings

- A mock same-turn new-chat success does not establish existing-chat resume, Desktop startup, cloud host behavior, token rotation, or live account portability.
- Do not rename a persisted chat's provider or rewrite its history to hide the incompatibility.
- Do not handle a cancelled/expired credential mutation as an ordinary recoverable read failure.
- Tests must exercise natural process exit with input still open; forcibly terminating the wrapper masks its shutdown bug.
- Do not use workspace ID alone as person identity.

- Recovered C1 timeout: on Darwin combining flock and lockf on one auth.lock descriptor can conflict with the process itself (EWOULDBLOCK). Use one shared flock protocol across Swift and Python; do not stack advisory-lock APIs.

- Independent integrated review reproduced recovery-state drift: a retained runtime actor can keep an old lease even after Desktop reconnects, while a separate health-check adapter incorrectly restores Ready. Recovery must reconcile the lease or prove old participants gone; health must not confirm an unresolved transaction.
