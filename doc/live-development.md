# Acquiring a skill during a running program

In [live-world.arti](../live-world.arti), the application records a tick, asks for a clamp it does not yet have, and passes the result to a second missing skill. A second call to the clamp uses the installed revision.

```lisp
(need "clamp" reading)
```

The host supplies `need` as a capability. At that call, `start` returns a suspension containing the arguments, locals, return frames and remaining evaluation fuel. An application with a fixed result can supply it with `resume`. To resolve a missing skill, `resolve-need` looks up the active revision in the selected environment. On a miss it calls the supplied developer, checks the proposed program's name and arity, and submits the candidate to the route's evaluator. A passing revision becomes active only if the route still has its expected value. The revision executes on the suspended call stack and may request another skill.

The suspension belongs to its thread and can be resumed once. A rejected proposal leaves it available for another attempt. Once the installed skill starts, the continuation is spent even if that skill raises an error. Suspensions live in memory. SQLite retains the implementation, its check and the deployment for later processes. A host callback that calls back into checked Lisp synchronously must return before the outer program can suspend.

## Run the experiment

```sh
hy live_project.hy --fixture --out .articoder-runs/live-world-fixture
hy live_project.hy --live --out .articoder-runs/live-world-subscription
```

Use a fresh output directory for each run. Both modes create two small Git projects and run the normal project coder with baseline CI, a failing acceptance test, regression tests and review. The subscription mode uses Sol 6.2 High. The deterministic mode replays Lisp responses through the same harness. An independent evaluator loads just the published skill from Git, binds its arithmetic capabilities and tests it on inputs withheld from the coder.

During the second break the existing [developer evolution experiment](developing-the-harness.md) compares two developer revisions, deploys the winner and pins it for the second Git repair. The simulator verifies the exact sequence of effects before and after each break, starts another task and reopens the store. Each task receives its own tick. The acquired skills persist across all three.

Open `summary.json` for the effect traces, Git commits, developer revisions and per-skill results. Each Git project run has a `report.json` and an `activity.sqlite3` journal. In the first supervised subscription run the input 12 produced one tick followed by clamp 10, offset 13 and reuse 10. The complete experiment used 12 subscription calls. Both later tasks reused the installed skills with zero calls. The measured developer improvement in this experiment applies to a recurring planning task.

## Use a skill inside the coder

A checked project strategy can request an operation between existing stages.

```lisp
(defprog develop [files]
  (baseline! files)
  (select! (need "plan-reading"))
  (prove-gap!)
  (review! (verified-patch!)))
```

The host passes `skills=[space, environment, developer]` to `experiment` and supplies a checked strategy through the usual strategy route. The skill store has its own capability bindings. The normal host checks still require the verified patch and the configured review before publication. The integration test counts baseline runs in the activity journal and checks the resulting Git branch. [Project strategy test](../test_project_need.hy)

For an editor working on another editor, the checked [development loop](../develop.arti) takes the editable target, the judge, the editor and the edit budget independently. A caller can use `(develop target judge editor 2)` for self-editing or pass the same judge a different target. The judge returns evidence or `None`. The editor receives the current target and that evidence.

## Compare the developers on other work

The evolved strategy can skip planning on a familiar clamp repair. To measure transfer, run both immutable developer revisions on event deduplication and strictly overlapping interval coalescing. Each pair starts from the same Git commit, sees the same public contract and gets eight requests per run. The verifier introduces the independent tests after all candidates have been published. Two repetitions per task give eight runs in total.

```sh
hy project_trials.hy --live --store .articoder-runs/live-world-subscription/evolution/space.sqlite3 --out .articoder-runs/paired-repairs
```

Use `--fixture` for deterministic replay. The report records the strategy revisions, failures, verification results, call counts, timings and tie rule. The live world summary also records elapsed time from each break to independent validation, activation and the first returned skill result.

## Distill a simulated policy

```sh
hy learned_policy.hy --out line-policy.json
```

A lookahead teacher labels five states on an integer line. Articoder fits 25 checked policies, confirms the selected candidate on fresh episodes and checks a separate activation suite before replacing the teacher. The experiment reopens the SQLite route and runs another three episodes. The report includes the learned form and the number of teacher lookahead operations used by the retained policy.
