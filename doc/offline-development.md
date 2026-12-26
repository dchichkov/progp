# Offline development in ProGP

[Articoder’s develop loop](../develop.arti) drives three workflows. Each run has a fresh native ProGP episode store, a JSONL export and local candidates. Nothing publishes to Git or connects to the robot. Live inference is opt-in.

| Task | What runs in Arti | What the host grants |
| --- | --- | --- |
| [controller](../progp_offline/controller/develop-controller.arti) | Revise one C++ or Python source file, choose stages, check the results and judge | Isolated tools, Loona’s Newton rollout, separate revision files |
| [develop](../progp_offline/develop-module.arti) | Improve one pure `defprog`, retest and save a reviewed proposal | A fresh native VM per suite, with no inference or tool grants |
| [study](../progp_offline/study.arti) (default) | Reproduce and repair a scout, verify it on held-out views and retry old failures | Native scout admission, scoring and recorded observations |

## Setup

Run the examples from the ProGP checkout. The [launcher](../progp_offline/run) builds a small C++17 port in the ignored `.articoder-runs` directory. It uses the existing Loona host build, `libprogp-vm.a`, `progp-native`, `loona-client`, `build/deps` and the native exchange journal. Configure `LOONA_ROOT` (default `$HOME/loona`) and optionally `LOONA_HOST_BUILD` (default `$LOONA_ROOT/build/standalone/host`). Loona’s `scripts/build-native.sh` produces the host tools. Use a fresh `--out` directory on each run.

```sh
progp_offline/run --help
progp_offline/test
progp_offline/test --controller
```

The first test suite needs only the native host build. The last command also runs network-isolated C++ and Python targets on Linux with Bubblewrap, user namespaces, `prlimit`, GNU C++ and Python 3. It needs no GPU. Python is used for Python targets and by Loona’s existing Newton simulator. The development loop runs in the native Arti VM.

## Develop a controller

The [factory](../progp_offline/controller/factory.arti) tests the starting revision first. On a public host failure, `develop` may call Sol for a complete replacement. No editor receives the held-out cases. In [develop-controller](../progp_offline/controller/develop-controller.arti), each binding carries a receipt or propagates the first failure.

```clojure
(let [host (build [(get candidate 2) None None] "host")
      native (test host "native")
      simulation (if (get profile "newton-mm") (simulate native "newton") native)
      target (if x3 (build simulation "x3") simulation)
      checked (verify target (if x3 target host) "sil-hil")]
  (judge checked goal))
```

For a small host-only controller, use the [clamp contract](../progp_offline/controller/clamp.arti). This example intentionally starts with an incorrect C++ implementation. Substitute a `.py` file for Python. Point `--fixture` at a local replacement to try an edit without the API. With neither a fixture nor `--live`, only the supplied source is tested.

```sh
progp_offline/run --task controller --profile progp_offline/controller/clamp.arti \
  --source progp_offline/controller/start.cpp --live --budget-cents 15 --edits 1 \
  --out .articoder-runs/clamp
progp_offline/run --replay .articoder-runs/clamp
```

The default [soccer contract](../progp_offline/controller/soccer.arti) uses the recorded `experiments/2026-12-24/native/soccer/soc40-branch.usd` fork. To rerun on a compatible fork, pass `--world FILE.usd`. It requires Loona’s prepared `build/newton` environment and CUDA. The C++ cross-build also needs Loona’s `toolchains/gcc7` and `toolchains/host`.

```sh
progp_offline/run --task controller --edits 1 --live --budget-cents 15 \
  --goal 'Inputs are bounded integers. Keep stream input and use std::clamp.' \
  --out .articoder-runs/soccer
progp_offline/inspect .articoder-runs/soccer last
```

**Target contract.** A single file reads signed integers from stdin and prints one integer per input, in order. The profile is a pure `(defprog profile [] ...)`. It defines the objective, `native` and `sil` pairs of input and expected vectors, `newton-mm` (a positive minimum travel distance or `None`) and `x3` (a Boolean). Each split has 1–64 distinct inputs, with no overlap. All integers must fit in [−100000, 100000]. Change the profile to change the grading criteria. `--goal` adds guidance. This prototype does not build arbitrary repositories or execute model-provided shell commands.

- [Tool grants](../progp_offline/controller/tool) clear the environment, isolate compilation and execution in new namespaces, restrict file mounts, and bound CPU, output size and elapsed time. Failure to establish isolation stops the attempt.
- For Newton, the final native output supplies a speed in [0, 400] mm/s. The fixed drive turns for 233 ms, waits 500 ms, drives straight for 4108 ms and stops for 1000 ms. The simulator receives a bounded integer. The recorded fork, report and predicted USD stay with the revision.
- C++ profiles requesting X3 produce an AArch64 executable. The software-in-the-loop (SIL) check runs unseen inputs on both the host and QEMU Cortex-A53. Python runs on the host only.
- Hardware-in-the-loop (HIL) remains `pending` unless the caller supplies a trusted external `--hil FILE.json` containing exactly `{"revision":"…","artifact":"…","passed":true}`. Use the source revision and built artifact SHA-256 from the `verify` observation. A match records `reported`, a mismatch fails the gate. The caller is responsible for authenticating the receipt. The runner cannot attest hardware or dispatch a physical test.
- An offline pass exits 0 with `offline_passed: true`. Without a matching HIL receipt, `verified` stays false. Failures exit 1 and remain inspectable.

## Improve an Arti definition

```sh
progp_offline/run --task develop --out .articoder-runs/selector
progp_offline/inspect .articoder-runs/selector path 7
progp_offline/run --task develop --prior .articoder-runs/selector --from-test 5 \
  --edits 0 --out .articoder-runs/selector-recheck
```

The default fixture repairs [diagnose](../progp_offline/diagnose-start.arti). For a different module, pass `--source FILE.arti --goal TEXT --suite VISIBLE.arti --holdout BLIND.arti` and a fixture or live budget. Both suites accept the candidate as a callable and return a vector of failures. The VM enforces the original signature. Review the content-addressed proposal before using it. The [ancestry suite](../progp_offline/ancestry-contract.arti) and [blind suite](../progp_offline/ancestry-holdout.arti) illustrate this contract.

`--prior RUN --from-test ID` asks ProGP to load the compiled revision referenced by a module test event. It inherits the original suites and goal unless overridden. The new trace records the earlier trace head, event ID and revision. Use a corrected `--goal` to guide a retry. The original run remains intact.

## Repair a scout with Sol and Terra

```sh
progp_offline/run --out .articoder-runs/fixture
# This second command deliberately parks a failure and exits 1.
progp_offline/run --edits 0 --out .articoder-runs/parked
progp_offline/run --prior .articoder-runs/parked --out .articoder-runs/retry
```

The default fixture simulates review and editing. To run a real repair with recorded decisions as final held-out evidence, use a host checkout containing the exploration recording.

```sh
study="$HOME/loona/experiments/2026-12-24/native/exploration"
progp_offline/run --source "$study/scout.arti" --recording "$study/mission.jsonl" \
  --live --budget-cents 90 --edits 1 --out .articoder-runs/field
```

[Curriculum](../curriculum.arti) retains earlier cases while adding coverage, warnings and gaze. [Repair](../repair.arti) selects a failing execution and [reproduces](../reproduce.arti) the full observation, operators, choice and judgment before requesting advice. Sol reviews the failure. Terra generates a scout. [Verification](../verify-skill.arti) checks independent cases. [Consolidation](../consolidate.arti) saves a successful revision. [Reconsideration](../reconsider.arti) retries parked cases on new revisions. No motor action occurs.

## Trace and replay

[Trace](../trace.arti) records `development` and `physical` messages in the same `episodes.sqlite3` through native `send!`. The physical stream preserves the mission hash, line, observed scene and recorded decision. Held evaluations reference both the physical event and candidate. The [probe](../progp_offline/probe.arti) records scout operator arguments and results through `record!`. Native scoring checks agreement with the uninstrumented policy. For C++ and Python the evidence boundary is the tool invocation, including inputs, stdout, stderr, exit status and artifact hashes.

```sh
progp_offline/inspect RUN last
progp_offline/inspect RUN development ID
progp_offline/inspect RUN physical ID
progp_offline/inspect RUN path ID
progp_offline/inspect RUN lineage HELD_ID
progp_offline/run --replay RUN
```

`path` walks the episode board using [ancestry](../progp_offline/ancestry.arti). `lineage` joins a scout evaluation to the policy and observation. Exported `trace.jsonl` rows include timestamps, parents and the previous row hash. `summary.json` records the head, event count, remaining fuel and result. Keep the head separately for tamper detection.

Replay runs the pinned Arti logic against a fresh in-memory store, rechecks pure evaluations, and compares every exported event and summary. It consumes recorded model replies and native admission outcomes. Controller replay parses recorded stdout and stderr again and checks binaries, worlds and predictions. It does not call the API, compile a controller or rerun Newton. Use a new `--out` with the saved source and `--edits 0` for fresh execution. Replay exits 0 for a faithfully reproduced failure.

## API and privacy

Only `--live` uses the network. Set `OPENAI_API_KEY` or point `LOONA_KEY_FILE` to a private file (default `$LOONA_ROOT/.api_key`). [Inference](../progp_offline/infer.arti) selects `gpt-6.1-sol` on Flex for development and review, and `gpt-6.1-terra` on the default tier for policy edits. There is no tier fallback. A per-command allowance reserves 15 cents per call, with at most 2048 output tokens and a request under 32 KiB. Each scout edit can consume two calls per curriculum level. The allowance is a local guard, separate from provider billing.

Live prompts contain the named source, goal and relevant visible failure evidence. Treat source and diagnostics as potentially private. The exchange journal keeps the submitted request, visible assistant response, model, tier, usage and decision. Credentials, provider-private reasoning and opaque API state are excluded. The run directory also contains private observations and generated artifacts. Keep it local.

## Parallel search and training traces

ProGP already provides [forked search](../search.arti), a [population selector](../population-race.arti) and a [Hy activity journal](../audit.hy). In the native VM, `pmap` workers can evaluate pure functions. Model calls, SQLite access and effects need an owning process. [Race](../progp_offline/training/race.arti) requests 2–4 isolated native processes and records the join and selection in the parent episode board. This extension covers `progp_offline/run`. It does not change recording for the older Hy executors or Loona voice sessions.

### Run a search

This entirely local test produces one failed branch and two passing branches. It requires the native host tools and makes no API calls.

```sh
progp_offline/run --task develop --branches 3 --edits 1 \
  --branch-fixture progp_offline/diagnose-start.arti \
  --branch-fixture progp_offline/diagnose.arti \
  --branch-fixture progp_offline/diagnose.arti \
  --out .articoder-runs/local-search
progp_offline/run --audit .articoder-runs/local-search
progp_offline/run --replay .articoder-runs/local-search
progp_offline/inspect .articoder-runs/local-search/branch-1 last
```

For live search, omit all fixture options. The following example permits up to three calls in total.

```sh
progp_offline/run --task develop --branches 3 --edits 1 \
  --live --budget-cents 45 --out .articoder-runs/search
```

The allowance is divided across branches before launch. A live study needs up to six calls per edit across its three levels. Each branch gets the same starting program and contract. Repeated prompts can yield identical answers. The ranker considers passing revisions only, preferring fewer source bytes and breaking ties by ascending branch number. A selection marks an offline candidate for review. It grants no deployment or hardware approval.

The parent records a search ID, starting revision or source hash, fork count, budget, per-branch start and end times, calls, exit status, revision, trace head, ranking and winner. Each `branch-N` owns its own episode store, inputs and exchange journal. Slot IDs are stable regardless of completion order. Failed branches keep their evidence. Interrupted workers can leave partial records. The parent marks them incomplete and excludes them from selection. Parent replay reads the recorded join, audits complete siblings and repeats the selection. Replay a child directly to repeat its own Arti decision process.

### Export a training set

```sh
progp_offline/run --audit .articoder-runs/search .articoder-runs/selector
progp_offline/run --export .articoder-runs/dataset \
  .articoder-runs/search .articoder-runs/selector
```

Use a fresh destination. Select a search **root** to keep all siblings together. Supply any number of ordinary native runs. Fixtures contribute no model samples. The exporter reads original model messages as inert data and does not run the proposed code. Only local native development traces are eligible.

The [audit](../progp_offline/training/audit.inc) compares every trace row with its actual ProGP message, verifies the hash chain and joins requests, visible responses and decisions by session, turn and event. New runs check that journaling worked before sending a request and write `integrity.json` before publishing the summary. Missing or inconsistent records stop the export. A successful integrity check establishes consistency across the saved copies. It does not independently authenticate a party able to rewrite all copies.

The [Arti grading policy](../progp_offline/training/label-turn.arti) considers each response up to the next inference request. The dataset preserves all verdicts and deduplicates identical graded examples. A passing nonwinner remains positive. Only opposite grades with an identical prompt and evaluation context form a preference pair. Use the [file guide](../progp_offline/training/dataset.md) to join labels, separate related task families and distinguish offline rewards from live reinforcement learning.

Run `progp_offline/test` to exercise the local search, audit, tamper and fixture tests. On the machine with the original private pilot, `progp_offline/training/test "$PWD/.articoder-runs"` also checks a real same-prompt pair and a deliberately damaged journal copy without sending any requests.
