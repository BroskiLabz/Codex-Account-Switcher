# Automatic threshold quota window

Code commit: `65d7636` (worker `c2259fc`).

A compact **Quota window** menu now sits directly above the percentage threshold, with **5-hour** and **Weekly** options. Its persisted setting is independent of menu-bar display selection. Missing legacy settings decode to **5-hour**.

The selected raw quota controls the trigger, replacement threshold, and replacement ranking. The other reported window need not reach the chosen threshold, but a replacement with an explicitly exhausted or invalid quota remains excluded. Missing selected quota cannot silently fall back to the other window. Exactly the threshold does not trigger.

The screenshot case is covered directly: current five-hour97/weekly69, replacement five-hour100/weekly71, threshold99 selects the replacement in five-hour mode and no replacement in weekly mode. Additional cases cover persistence, controller refresh/selection, raw boundaries in both windows, missing selected data, unused-window exhaustion and candidate ordering.

Worker focused suite:15 tests passed. Independent review found no implementation defect and requested two active-other-zero cases; both were added. The integrated full Swift run passed211 tests across22suites, with two optional checks skipped (fish not installed; optional installed-CLI smoke not enabled). No user preference, account, Desktop process, or live session was changed. Unrelated Python/native suites were not repeated for this Swift-only feature.

The app bundle is rebuilt separately. Reopen only the companion to load the new UI. With an existing enabled99% threshold, the new default five-hour selection can make the screenshot's replacement eligible, so no automatic companion relaunch was performed during verification.

Release packaging **PASS**. Ad-hoc signature verified with `codesign --verify --deep --strict`; bundled bridge matches source. Live UI interaction was not performed.
