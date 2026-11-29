# A coder that remembers how to demonstrate a bug

A project coder can reuse the acceptance test from an earlier signed Git repair. This is useful when the same goal recurs with a different defect. Its witness policy decides whether to try that test or ask a model for a new one.

```lisp
(defprog witness [prior]
  (let [proof (if prior (check! prior) None)]
    (if (none? proof)
      (retry (fn [] (check! (request!))))
      proof)))
```

`request!` issues a test proposal. `check!` runs an issued proposal on the current checkout and returns a proof when an assertion fails. A passing test, a runner error or an occupied filename sends this policy down the fresh-test path. The same checked retry program controls both new witness requests and patch attempts. The host enforces their separate two-attempt allowances. [Witness](../witness.arti) · [Retry](../edit-retry.arti)

The host checks the prior report’s passing CI, verifies its patch against the published commit and its sole parent, and reads the new test from that Git tree. The goal must match exactly. The policy can inspect an issued record with `(get prior "commit")` or `(get proof "outcome")`. Only the exact proof issued by current-run CI permits patching. The resulting change must still pass the acceptance test, regressions and required review. The project journal records which witness it tried and the evidence for each decision.

## Run the comparison

Use a fresh directory for each command. The fixture and subscription modes run the same Git and CI operations. The live benchmark uses Sol 6.2 High with an eight-request allowance per repair.

```sh
hy witness_trials.hy --fixture --repeats 2 --out .articoder-runs/witness-trials
hy witness_demo.hy --fixture --trials .articoder-runs/witness-trials --out .articoder-runs/witness-release
```

Use `--live` in both commands to run the subscription experiment. Each task starts with a fixture-published reference test. Both developers receive the same prior report, goal and new buggy Git base. One always requests a fresh test. The other runs the prior test first. The comparison alternates their order and verifies each signed result against withheld cases. The tasks cover stable event deduplication and strictly overlapping intervals.

Both live comparisons passed all sixteen repairs, including their withheld checks.

| Sol 6.2 High subscription study | Fresh-test requests (4 repairs) | Reuse requests (4 repairs) |
| --- | ---: | ---: |
| Initial comparison | 17 | 12 |
| Independent repeat | 16 | 12 |

Across these runs, reuse saved nine model requests. The prior tests came from the fixture preparation step. These results measure reuse on recurring contracts. Transfer to a different goal still requires producing a suitable test.

The release command copies the study database, checks the pairing and underlying run receipts, and reruns the holdouts against the published branch tips. The challenger must pass every pair with fewer calls. Independent host cases check that the policy returns a genuine proof when the old witness is useful, when it passes unexpectedly, and when a new test needs a retry. Activation checks the expected active revision. A separate signed Git repair loads the deployed policy by its revision and compresses adjacent labels while preserving separated repeats. The report records the actual policy, model stages and withheld results.

## Use the policy on a project

```sh
hy project_agent.hy --subscription --root /path/to/checkout \
  --goal "The same goal as the prior run" \
  --witness-from /path/to/prior/report.json \
  --witness-store .articoder-runs/witness-release/deployment/space.sqlite3 \
  --out .articoder-runs/next-witness-repair --branch review/next-witness-repair
```

The prior report needs its sibling `change.patch`, and the checkout must contain the published Git objects. Omitting the report exercises the fresh-test path. Omitting the store selects the shipped Lisp policy. The top-level experiment pins the policy and retry source. Parallel child coders inherit the same pin. The host owns test execution, evidence identity, signing and publication.

Milestone reuse works separately. The shipped developer consults an ordinary Lisp table of goals and plans. The first entry with an exact goal and all required files wins. Editing the table teaches another recurring plan without adding a branch to the developer. Both stored program revisions and authorized Git repository values also answer `(history value)` with the pinned revision and its reachable ancestors, including both sides of a merge. [Recall program](../recall.arti) · [Milestone data](../milestones.arti) · [Project developer](../project-strategy.arti)
