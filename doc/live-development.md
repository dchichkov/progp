# Acquiring a skill during a running program

In [live-world.arti](../live-world.arti), the application records a tick, asks for a clamp it does not yet have, and passes the result to a second missing skill. A second call to the clamp uses the installed revision.

```lisp
(need "clamp" reading)
```

The host supplies `need` as a capability. At that call, `start` returns a suspension containing the arguments, locals, return frames and remaining evaluation fuel. An application with a fixed result can supply it with `resume`. To resolve a missing skill, `resolve-need` looks up the active revision in the selected environment. On a miss it calls the supplied developer, checks the proposed program's name and arity, and submits the candidate to the route's evaluator. A passing revision becomes active only if the route still has its expected value. The revision executes on the suspended call stack and may request another skill.

The suspension belongs to its thread and can be resumed once. A rejected proposal leaves it available for another attempt. Once the installed skill starts, the continuation is spent even if that skill raises an error. The simulated world also saves each supported suspension, its completed effects and candidate evidence in SQLite. Each task in the run summary lists its checkpoint IDs. A host callback that calls back into checked Lisp synchronously must return before the outer program can suspend.

## Run the experiment

```sh
hy live_project.hy --fixture --out .articoder-runs/live-world-fixture
hy live_project.hy --live --out .articoder-runs/live-world-subscription
```

Use a fresh output directory for each run. Both modes create two small Git projects and run the normal project coder with baseline CI, a failing acceptance test, regression tests and review. The subscription mode uses Sol 6.2 High. The deterministic mode replays Lisp responses through the same harness. An independent evaluator loads just the published skill from Git, binds its arithmetic capabilities and tests it on inputs withheld from the coder.

During the second break the existing [developer evolution experiment](developing-the-harness.md) compares two developer revisions, deploys the winner and pins it for the second Git repair. The simulator verifies the exact sequence of effects before and after each break, starts another task and reopens the store. Each task receives its own tick. The acquired skills persist across all three.

Open `summary.json` for the effect traces, Git commits, developer revisions and per-skill results. Each Git project run has a `report.json` and an `activity.sqlite3` journal. In the first supervised subscription run the input 12 produced one tick followed by clamp 10, offset 13 and reuse 10. The complete experiment used 12 subscription calls. Both later tasks reused the installed skills with zero calls. The measured developer improvement in this experiment applies to a recurring planning task.

## Inspect, preview and recover a checkpoint

At the first break, the application has executed `(tick!)` and is waiting at `(need "clamp" reading)` with argument 12. A checked program can use `(inspect id)` when the host supplies the journal’s read capability. The CLI uses this same expression. Its report includes the pinned application revision, source form, arguments, contract, remaining fuel, last effect, claim status and every recorded candidate with its evidence.

Try the following with a fresh directory. Each command starts a separate process. You can also inspect the IDs in a completed live run against its `space.sqlite3`.

```sh
dir=.articoder-runs/checkpoint-demo
mkdir -p "$dir"
db="$dir/world.sqlite3"
id=$(hy checkpoint_world.hy save --db "$db" | python -c 'import json,sys; print(json.load(sys.stdin)["id"])')
hy checkpoint_world.hy inspect --db "$db" --id "$id"
hy checkpoint_world.hy preview --db "$db" --id "$id" --variant bad > "$dir/bad.json"
hy checkpoint_world.hy preview --db "$db" --id "$id" --variant good > "$dir/good.json"
hy checkpoint_world.hy promote --db "$db" --id "$id" --preview "$dir/good.json"
hy checkpoint_world.hy recover --db "$db" --id "$id"
```

The comparison is an ordinary checked program. Each call to `trial` yields to the simulator, which binds the indicated revision, restores a fresh copy of the checkpoint and collects its result and ordered effects.

```lisp
(defprog compare [base candidate]
  [(trial base) (trial candidate)])
```

For input 12 the incumbent returns 10. The bad clamp returns 9 and fails the eight-case clamp suite. The equivalent replacement returns 10 and passes. Preview appends both trials’ evidence and leaves the live route and effect trace intact. Promotion looks up the recorded evidence, reruns the route’s independently authorized evaluation and atomically checks the expected active revision. A failed candidate, edited receipt or superseded target revision leaves the incumbent in place.

Recovery loads the pinned application and validates the checkpoint before claiming it. It rebinds the simulated environment and resolves outstanding skill requests against the installed routes. The process-loss test kills the owner immediately after its SQLite commit and starts a new interpreter. The recovered and uninterrupted runs both yield `[["tick!"], ["clamp", 10], ["offset", 13], ["reuse", 10]]` and result 10. A second claim fails.

Version 1 supports a direct host call in a single checked root frame, scalar or acyclic list locals, and named capabilities on the operand stack. The simulator’s effects are data. A crash *after* the recovery claim spends the checkpoint and requires operator intervention. Coordinating a restart with an external actuator and serializing arbitrary host stacks remain open.

## Replay a synthetic development run

```sh
hy -m unittest test_request_replay test_replay_development
```

The development test records planning, acceptance-test generation, editing and review on a temporary Git repository. A second run opens the cassette read-only, starts from the same commit and produces the same patch. A deterministic evaluator runs the checked clamp against fixed inputs so both passes see identical tool results. Git publication and the activity journal run locally on both passes.

The cassette keys each synthetic Lisp reply by stage, public model policy and a digest of the full rendered request, including its response contract. Changing the goal, contract, stage, model or effort produces a replay miss before a provider is called. The cassette stores fingerprints and synthetic replies. The existing activity journal holds the original traffic.

## How much Lisp does the proof take?

The world names the two intermediate results with `let`. It uses five lines and five levels of nesting, down from eight of each. The names add seven characters and make the value saved at each break visible. The world and the default project strategy both use the existing sequencing of `defprog` bodies. The strategy still groups its two repair stages with `do` inside the conditional. The checked comparison takes two lines. The larger Hy implementation accounts for restoring evaluator state, isolating trials and atomically claiming a checkpoint. [World](../live-world.arti) · [Project strategy](../project-strategy.arti) · [Comparison](../preview.arti)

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
