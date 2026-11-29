# Developing the project coder

The project coder reads [a checked Lisp program](../project-strategy.arti) to decide how it develops a Git revision. The host supplies a checkout, a model connection, CI, review and a publisher. A strategy can change how it selects a milestone. To publish, it must return the patch issued by the checked repair or submitted plan. A project with guidelines also requires the recorded review. The shipped strategy consults a checked recall program and a table of milestones. Its initial entry covers the exact goal “Bound the reading to the inclusive range from zero to ten.” with `value.hy` present. Unmatched goals go through the planner. A separate checked policy can reuse the acceptance test for a recurring goal. [Recall](../recall.arti) · [Acceptance witnesses](acceptance-witness.md)

The experiment starts from the [original strategy](../fixtures/project-strategy-baseline.arti) so both versions can be measured on the same tasks.

```lisp
(defprog develop [files]
  (do
    (baseline! files)
    (select!)
    (review!
      (if (submitted-plan?)
          (execute-plan)
          (do (prove-gap!) (verified-patch!))))))
```

The strategy is a program value. A branch can edit one subtree by its zero-based path and expected old form. The Git editor and revision store use the same replacement operation. On the original strategy, this proposed edit reuses a known milestone on one goal and falls back to the planner for other work.

```lisp
(edits (edit-form "project-strategy.arti" [3 2] (select!)
  (if (= (goal) "Bound the reading to the inclusive range from zero to ten.")
    (if (contains? files "value.hy")
      (select! '(milestone "Bound the reading." ["value.hy"] "Review the boundaries."))
      (select!))
    (select!))))
```

## Reproduce the experiment

From a checkout with the project dependencies installed, give each run a fresh output directory. Both modes run Git, acceptance tests, regression CI, review and the independent holdout. The fixture supplies recorded-style deterministic replies. Live mode uses the signed-in subscription with Sol 6.2 High for the structural edit and the final repair. The paired comparisons use the same deterministic provider and eight-call allowance for each strategy.

```sh
hy harness_evolution.hy --fixture --out .articoder-runs/evolution-fixture
hy harness_evolution.hy --live --out .articoder-runs/evolution-live
```

[Evolve](../evolve-project.arti) takes the incumbent as its starting program. [Develop](../develop.arti) asks the judge for evidence and spends a bounded number of edits. [Discover](../discover.arti) scores candidates, confirms the challenger against the incumbent on fresh checkouts and preserves the incumbent on a tie. The host checks the selected revision against an additional project before switching the active route with an expected-current revision. The next job reads that route in the same process. The SQLite store retains both callable revisions.

| Project trial | Incumbent model turns | Successor model turns |
| --- | ---: | ---: |
| Search, known goal and file | 4 | 3 |
| Fresh initial defect, known goal and file | 4 | 3 |
| Fresh file and unfamiliar goal | 4 | 4 |
| Activation gate, known goal with file absent | 4 | 4 |

On the live run the successor emitted an acceptance test, a repair and a review. The independent oracle exercised the published function on every integer from −37 through 41. The model's strategy edit took 6.88 seconds. The final subscription-backed repair including Git, CI and the holdout took 19.64 seconds. These timings describe one run on one machine. A repeated goal and different initial defects test reuse of a plan. Broader improvement across unrelated repositories remains an open experiment.

Open `report.json` for the strategy edit, revision IDs, trial measurements and paths to each job. The development model call is journaled in `development.sqlite3`. Each project run has its own report and model journal. `space.sqlite3` contains revisions, checks and the active route. The subscription records usage without a dollar estimate.

To reuse that deployment in a later process, pass its store to the ordinary project runner. The runner pins the active `develop` revision in the selected environment before it starts the job and records the revision in the job report.

```sh
hy project_agent.hy --subscription --root /path/to/project \
  --strategy-store .articoder-runs/evolution-live/space.sqlite3 --strategy-environment project \
  --goal "Bound the reading to the inclusive range from zero to ten." \
  --out .articoder-runs/next-reading --branch review/reading
```

## Integration and review

[Integrate](../integrate.arti) combines independent changes to the same checked program. It asks for review of the structural diff, then calls a supplied activation capability. A disjoint edit on each side produces a callable revision with both parents. A conflicting edit reports its subtree path. A declined review leaves the original route active. The authorized evaluator still checks the candidate when activating it.

```lisp
(defprog integrate [base left right review activate]
  (let [candidate (merge left right)]
    (if (review (diff base candidate))
      (activate base candidate)
      base)))
```

The same store supplies `source`, `version`, `history`, `fork`, `commit`, `edit`, `diff` and `merge` through `Space.operations()`. The caller chooses which capabilities to give a program and which environment it may activate. Git project forks retain their signed commits, published branches and independent acceptance tests.

## How the experiments fit together

| Reference | Practical expression |
| --- | --- |
| [Bounded development](../abstract/prog.hy) | The same judge/edit loop accepts a function, a developer, or the project strategy as its candidate. |
| [Self-editing](../abstract/self_edit.hy) | The editor receives the strategy's own source and returns a guarded Lisp subtree replacement. |
| [Mail](../abstract/mail.hy) | The existing checked agents retain their private mail, subscriptions and review exchange while project plans can call them as workers. |
| [Develop and deploy](../abstract/process.hy) | Candidate and incumbent run on separate Git projects. The active route changes after independent evaluation. |

Ordinary `defprog` supports lexical `fn`, `let`, `if`, sequencing, quotation, vectors and application. Each role receives explicit capabilities. Application code, search, evaluation and the project strategy use the same evaluator. Existing `defagent` plans retain their repository and identity semantics. A new organizational workflow can compose existing capabilities as a program.

The project strategy currently selects and orders whole host stages. Source checkout, test execution, signing, model transport and the final publication gate stay in the host. The next research question is which smaller stages can move into editable forms while their evidence stays independently checkable. Live hardware, Isaac Sim, and learned control policies remain longer-term examples.
