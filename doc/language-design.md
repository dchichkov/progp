# Program Processing research

The prototype starts with small, checkable repairs in Hy and Python. The research question is whether the same operations can express a developer that improves itself while its programs run.

## A researcher expressed as a search (proposed)

The original sketch applies the same best-of-many pattern to the developer itself. Here the benchmark judges a coder by the programs it repairs.

```lisp
(defagent researcher [agent benchmark]
  (best
    (parallel-map
      (fn [a] (revise a "Improve performance"))
      (fork agent 128))
    benchmark))
```

The runnable researcher proposes two children, saves each valid definition as a revision, and tests the best challenger on fresh tasks. The sketch leaves open how to express those choices in model-generated Lisp. [Runnable examples](../README.md#articoder--a-first-glimpse) · [Benchmark and results](experiments.md#a-researcher-revises-the-coder)

## A continuously self-programming system (proposed)

The proposed system runs three loops concurrently. One acts in the world and calls for help when a skill is missing or fails. The second improves the skills. The third improves the developer that writes them.

```lisp
(defrepo mind)
(defenv world "isaac")

(concurrently
  (forever
    (execute! mind world
      :on-missing coder
      :on-failure debugger))

  (forever
    (optimize! mind
      :objective performance))

  (forever
    (optimize! coder
      :objective development-efficiency)))
```

## Designing specifically for LLMs

Direct generation by a language model is a design objective. A model should be able to express a parallel search in a few forms and make a local repair in one. Six properties guide the grammar and runtime design.

- Compact expressions that keep the token cost of development processes low.
- An unambiguous grammar that supports structurally constrained generation.
- Local edits that identify the form to replace and refer to existing definitions and revisions.
- Explicit holes for incomplete programs, so an agent can work on one missing capability at a time.
- Compact execution context, such as the failing form, relevant bindings and observed result.
- Machine-checkable contracts and compositional semantics, so a replacement can be checked where it will be used.

We prefer to show the model the Lisp forms available to its role on the current turn. Lisp is concise, the model can read it directly, and the form already shows the syntax of the reply. A reviewer sees a `send!` form with the recipient and thread filled in, supplies a sentence and a score, and returns the completed form. The harness checks it against the same pattern. When English helps explain what to review or why, `defturn` keeps that guidance beside the form so both can be revised together.

Grammar-constrained decoding could let a model emit a well-formed Articoder edit directly. The runtime would resolve its references and test its behavior. A later experiment could fine-tune an open-weight model on Articoder programs and the transformations that succeeded, using revision history and evaluation results as training data.

## Naming the project

The proposed short name is **Articoder**. APL already names the array programming language.

| Component | Proposed name or choice |
| --- | --- |
| Language | Articoder |
| Source extension | `.arti` |
| Runtime | Articoder Runtime |
| Interactive environment | Articoder REPL |
| Program repository | Articoder Store |
| Initial implementation | Hy / Python |
| Research area | Program Processing |

The initial implementation should be small enough that a researcher can see what the harness itself contributes. Hy macros could expose the language forms, with Python implementing storage, scheduling and versioned dispatch. Hy's access to Python libraries would let a harness call a test runner or PyTorch directly. The design test is whether different agent frameworks can be expressed as programs using those same primitives. [Hy language overview](https://hylang.org/)

## Values and elementary operations

| First-class value | What another program can do with it |
| --- | --- |
| Program or policy | Inspect its representation, call it, or propose a replacement for the same capability. A revision might contain a Lisp form, Python function or reference to learned weights. |
| Agent | Execute it as a developer or pass its revision to another developer as the subject of an edit. |
| Repository and revision | Create a repository inside a computation. Give a worker a branch it can advance, or give an evaluator an immutable revision it can reproduce. |
| Execution and checkpoint | Inspect a particular invocation, including the code and inputs it used. Save enough state at a declared boundary to continue it. |
| Specification and evaluation | Pass around examples, predicates, tests or objectives. An evaluation records which revision ran, against which specification, under what conditions, and with what result and cost. |
| Environment | Supply a test fixture, simulated world or physical interface to an execution. A simulator can expose a snapshot that several executions share as a starting point. |

| Proposed operation | Effect |
| --- | --- |
| `repository`, `version`, `fork` | Create a versioned repository, obtain its current immutable revision, or start independent branches from that revision. |
| `synthesize`, `revise`, `revise!` | Synthesize an implementation from a partial specification, transform a value into a new revision, or advance a branch to the revised version. |
| `execute`, `observe` | Start a revision in an environment and read its trace, local values, exceptions and observations as data. |
| `suspend`, `resume` | Capture an execution at a checkpoint and continue from it with a compatible revision and environment state. |
| `test`, `evaluate` | Check required behavior and measure objectives such as latency, accuracy or cost. Keep the evidence for both accepted and rejected candidates. |
| `diff`, `merge` | Inspect changes since a common ancestor and combine compatible changes into a new revision. A conflict returns work for the caller to resolve. |
| `activate`, `rollback` | Select a revision for live calls in an environment, or route future calls back to a previous revision. |

The store content-addresses program revisions and links evaluations to the tested revision. For coder research, publishing a selected revision materializes the executable Lisp source in a Git branch. General manifests with pinned dependencies and references to larger artifacts remain proposed extensions.

## Debugging and deployment during execution

Suppose a call to a missing implementation suspends. The debugger receives the requested contract, arguments, trace and dependency versions. It can reproduce the failure in a disposable environment and try several repairs from the same checkpoint. A passing repair can be merged into the repository. The suspended caller can opt into that revision at a compatible restart point. The proposed Python runtime would instrument explicit checkpoints, for example with coroutines. An arbitrary unwound Python stack offers no such restart point.

Run the offline suspend/repair/resume benchmark from the repository root.

```sh
hy suspend_repair_resume.hy
```

In a fresh in-memory store, the initial clamp passes diagnostic CI but returns 9 instead of 5 for `[9, 0, 5]`. The demo saves the revision and arguments at call entry, commits a deterministic child repair, and checks the child against all six clamp cases. Replaying the checkpoint returns 9 on the original revision and 5 on the child. After the child passes full CI, the demo activates it and the next routed call returns 5. The report includes both revision IDs, CI results, and deployment history.

A proposed simulation policy could activate a candidate after a local test, run broader regressions asynchronously and revert the active revision on failure. Extending activation to other checkpoints or to the coding harness itself would require compatible checkpoints and a representation for the harness.

Speculative execution needs an environment that supports isolation. Two repairs can replay one simulated scene independently. A physical gripper has only one position, and rolling back its controller cannot put a dropped object back on the table. A small trusted substrate would own device access, actuator limits, resource budgets and the authority to activate on hardware. Generated Python would interact with devices through that boundary. A mutable agent could propose changes to deployment policy within those limits.

## Why robotics motivates several timescales

Consider a robot asked to pick up an unfamiliar cup. The task supplies one behavioral specification against which several implementations can be compared.

- **During the attempt**, an existing controller handles time-sensitive motion. At a skill boundary the system could retrieve a grasp routine, invoke a vision-language-action model (VLA) or synthesize a short program. A vision-language model (VLM) could inspect camera observations to help diagnose a failed grasp.
- **Between attempts**, workers could fork the scene in Isaac Sim and try alternative grasps. A Eureka-style search could propose reward functions, train policies with reinforcement learning (RL) and rank the policies by actual grasp success on new scenes. Distillation could use trajectories from an expensive model-guided controller to train a cheaper policy for frequent use. [NVIDIA Isaac Sim](https://developer.nvidia.com/isaac/sim) · [Eureka reward discovery](https://eureka-research.github.io/)
- **Across tasks**, a researcher could use the history of failed grasps, repairs and compute costs to improve the developer. For example, a revised harness might learn when retrieving a skill is worth trying before paying for synthesis. Its evaluation would measure the cost and success of subsequent development.

## Minimal prototype and expressivity benchmarks

1. Build a Hy front end and a Python runtime for a small, deterministic function-repair task. Store source, syntax trees, hashes and parent revisions. Expose branch creation, one model-backed transformation and a test runner in an interactive session.
2. Run the serial and parallel harnesses on identical tasks and budgets. Demonstrate one failure that can be observed, suspended, repaired on a fork and resumed at an explicit boundary. Verify that activating the repair affects the next call and that the old revision can still run.
3. Put the serial harness in the same store. Have the researcher return a revised coder, evaluate both on held-out repair tasks at equal budgets, and record the outcome even if the incumbent wins. This is the first bootstrapping experiment. Simulation and learned policies come after it.

| Harness | Proposed target for orchestration code |
| --- | ---: |
| Basic coding agent | 5–10 lines |
| Iterative repair | 10–20 lines |
| Parallel best-of-N search | 5–10 lines |
| Evolutionary program search | 10–20 lines |
| Eureka-style reward discovery | 15–30 lines |
| Agent improving a coding harness | 10–30 lines |
| Continuously self-programming robot | 20–50 lines |

These are design targets. Count the harness body and report separately the primitives, custom helpers, tools and evaluators it requires. Compare with a Python harness on the same tasks. Alongside lines and tokens, record task success, time to first passing revision and compute per successful repair.

**The first milestone is a bootstrapping experiment.** Express a coding harness in about a dozen lines, run it in an Articoder interpreter, then run an agent written in Articoder that improves that harness. Measure the improvement on repair tasks the agent has never seen.
