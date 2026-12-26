# Articoder

Articoder is a Lisp-inspired language for systems that revise their own code as they run.

Consider a program that sorts a list of numbers written as French words, English words, or decimal numerals. It has to recognize that `quatre-vingts`, `eighty`, and `80` all have the same value and keep them in their original order. The naive version delegates the job of reading the numbers to agents, then sorts the entries with quicksort. In one run, the agents made 1,060 model calls to read 3,000 entries.

```lisp
(quicksort numbers)
```

Now give an agent the sorting program itself to revise.

```lisp
((optimize quicksort) numbers)
```

Here, `quicksort` is a stored revision. The optimizer tests whether a revised program produces the same stable ordering while sending fewer jobs to model workers. The outer call runs the winning revision on the same numbers.

| Phase | Model or compute | API calls | Input tokens | Cache reads | Cache writes | Output tokens |
| --- | --- | ---: | ---: | ---: | ---: | ---: |
| Run the naive sort | Luna Flex, reasoning `none` | 1,060 | 1,745,236 | 1,710,720 | 31,336 | 15,896 |
| Optimize the program | Luna Flex, reasoning `low` | 3 | 819 | 0 | 0 | 1,742 |
| Run the optimized revision | Local CPU | 0 | 0 | 0 | 0 | 0 |

`optimize` is a Lisp program built from the existing [develop](develop.arti) and [discover](discover.arti) forms:

```lisp
(defprog optimize [program]
  (let [candidate (develop program
                           (fn [revision] (check-improvement program revision))
                           (fn [revision reason] (propose-child program revision reason))
                           3)
        result (discover program [candidate] trial fresh)]
    (nth 0 result)))
```

See: [How the optimizer selects a revision](doc/experiments.md#optimizing-a-stored-program)

See also: [What if a number is misspelled?](doc/experiments.md#what-if-a-number-is-misspelled)


## Articoder — a first glimpse

**A program retrieves evidence.** A caller can use one [retrieval service](doc/retrieval.md) for a collection, an agent with search tools or a faster policy learned from its choices.

```lisp
(retrieve "manuals" "the server is offline" "find the restart procedure" 3)
```

**A coder repairs a program.** Give it a repository and a checkable goal. This is the complete Articoder definition for a single goal.

```lisp
(defagent coder [repo goal]
  (until (satisfies? repo goal)
    (revise! repo goal (diagnose repo))
    (test! repo))
  repo)
```

Try `hy coder.hy --fixture`. The starting clamp returns 9 for an upper bound of 5. The fixture supplies one Lisp repair and all six cases pass. The same loop accepts a nested list of goals. It repairs the first failing leaf and rechecks the whole list. [Installation](doc/getting-started.md#installation) · [Recursive coder and supervisors](doc/agent-plans.md)

**A parallel program searches several revisions.** Each fork starts with the same median function. The evaluator checks every triple of integers from −2 to 2 before choosing a winner. Run `hy parallel.hy --fixture` to exercise the checked search strategy. The same operations are available in submitted project plans.

```lisp
(defprog search [program goal n worker judge]
  (best (pmap (fn [branch] (worker branch goal))
              (fork program n))
        judge))
```

**The project coder can develop its own strategy.** Its ordinary Git development loop lives in [project-strategy.arti](project-strategy.arti). Articoder edited the strategy as Lisp, compared the candidate with the incumbent, and deployed the winner for its next job. [Run the experiment](doc/developing-the-harness.md) · [How the coder reuses acceptance tests](doc/acceptance-witness.md)

**A coder improves a coder.** Here the repository contains the developer itself. Each iteration loads the coder at the current revision and gives it a repair benchmark it still fails. Its edit becomes the coder that runs on the next iteration.

```lisp
(defagent evolve [repo suite]
  (until (satisfies? repo suite)
    ((agent-at repo 'coder) repo (first-failing-goal repo suite)))
  repo)
```

Run `hy evolve_coder.hy --fixture` for two generations. The driver uses `evolve-coder!`, a macro for the loop above. The first child learns to send a counterexample. The second sends enough evidence to solve both clamp and median in one repair call each.

**A researcher compares developers.** Where the parallel coder forks a median function, this one forks the coder itself. The checked researcher scores challengers on search tasks and compares the finalist with its parent on fresh tasks. The first candidate wins a tie.

```lisp
(discover incumbent candidates search-score fresh-score)
```

The full researcher confirms the strongest challenger against its parent on fresh tasks. Run `hy researcher.hy --fixture` to reproduce a tie that keeps the parent. In a recorded live run, a coder that sent only the first failure solved both fresh tasks with 46 fewer input tokens. [Coder experiments](doc/experiments.md#a-researcher-revises-the-coder)

**A reviewer can improve while a review is waiting.** Both calls receive the same trial score. The first finishes on its pinned reviewer, while the second uses the tested successor. [Run the process experiment](doc/processes.md)

**A running program can release its successor.** This excerpt from the median example runs inside the active revision. The current call finishes on its pinned code. The next call uses the child that passed CI.

```lisp
(let [next (revise! self '(max (min left middle) (min (max left middle) right)))]
  (do (ci! next) (deploy! next)))
```

Run `hy self_release.hy` to see both calls. For a failing invocation, `hy suspend_repair_resume.hy` replays one checkpoint on both revisions before activating the repair. The original research sketch extends this to three concurrent loops. One acts in the world, one improves the skills, and one improves the coder. [Proposed continuous system](doc/language-design.md#a-continuously-self-programming-system-proposed)

**A running program can acquire a missing skill.** In `(need "clamp" reading)`, the caller pauses while the Git-backed coder implements and tests the clamp. The caller resumes at that expression with its locals and remaining fuel. Run `hy live_project.hy --fixture --out .articoder-runs/live-world` to see two skills installed and the developer replaced during one simulated task. Each break has a durable ID. Use it to inspect the call, compare a replacement or recover after process loss. [Live development](doc/live-development.md) · [Run the checkpoint example](doc/live-development.md#inspect-preview-and-recover-a-checkpoint)

## Foundational design principles

- **Programs as data.** A Lisp form can be read, changed locally, and run again.
- **Agents as programs.** A developer has a definition that another program can inspect, compose, version, and call.
- **Repositories as values.** A worker gets a fork it can advance. An evaluator gets an immutable revision it can reproduce.
- **Development as computation.** Synthesis, debugging, testing, merging, and deployment belong inside programs.
- **Learning as program transformation.** Synthesis, reinforcement learning, and distillation can produce different implementations of the same specification.
- **Continuous execution.** A system can acquire a capability within the lifetime of the task that needs it.
- **Recursive programmability.** The development harness is itself a candidate for development.

Every running coder has an identity and a private mailbox. A coder can leave itself a note with `(send! (identity) '(note "Check the upper bound"))` and read it with `(mail)`. Project commits carry that identity’s SSH signature, and review replies use the same address. [Identity and mail](doc/communication.md#coder-identity-and-private-mail)

## Designing for language models

On a model turn, Articoder supplies the Lisp forms available to that role and reads the reply as Lisp. English can explain the goal alongside the forms. A project coder can return a whole supervisor as a `defagent` inside `run-plan`. The host validates the plan and binds it to a checkout. A submitted `defprog` can fork and compare project branches using lexical functions, `pmap`, and `best`. [A model-submitted plan](doc/agent-plans.md#what-the-model-can-emit)

A coder can inspect its work directly with `(todo)`, `(guidelines)`, `(plan)`, `(step)`, `(goal)`, `(budget)`, and `(cost)`. For example, `(revise! repo goal (todo 1 1))` passes the first backlog entry to the repair. On a writable project fork, `(push '(item open "Review mail") (todo))` adds an entry in a signed revision. [Work inspection and editing](doc/agent-plans.md#inspect-the-work)

A supervisor can inspect a child's live goal and stage with `(progress)`. A worker sends a private blocker to `(supervisor)`, and the supervisor can turn its title into a signed TODO, reply, and close the TODO after CI passes. [Runnable Lisp plan](supervised-fix.arti) · [Supervising a worker](doc/agent-plans.md#supervising-a-worker)

The design goal is a small grammar in which a model can name an existing revision, express an incomplete program, or replace one subtree. The execution, environment, specification, and evaluation should be values it can pass to another agent. A robot might run a controller during a grasp, fork an Isaac Sim scene between attempts, then use results across tasks to improve the developer. Replaying a simulation is possible even when a physical action is irreversible. [Language design and robotics](doc/language-design.md)

## Try the prototype

In a Git checkout, activate a Python 3.10–3.15 virtual environment and run the offline clamp example.

```sh
python -m pip install hy==1.3.1
hy coder.hy --fixture
```

The fixtures run offline. The first bootstrapping experiment is to express a coder in about a dozen lines, let another agent revise it, and measure whether the new developer solves unseen tasks at the same budget. Count the helpers and evaluators as well as the visible Lisp. [Expressivity benchmarks](doc/language-design.md#minimal-prototype-and-expressivity-benchmarks) · [Open questions about the examples](FEEDBACK.md)

## Documentation

| To explore | Read |
| --- | --- |
| Installation, the clamp task, and live backends | [Getting started](doc/getting-started.md) |
| Recursive coders, supervisors, standalone forks, and model-submitted plans | [Composing agents](doc/agent-plans.md) |
| Parallel search, self-editing, and researcher benchmarks | [Experiments](doc/experiments.md) |
| Develop Arti, C++ and Python, inspect parallel searches and export training traces | [Offline development](doc/offline-development.md) |
| SQLite history, runtime CI, activation, rollback, and Git branches | [Revisions and releases](doc/revisions.md) |
| Developing a milestone from project documents and inspecting its context | [Project coder](doc/project-coder.md) |
| Inspecting working revisions and following a coding job in chat | [Desktop and terminal](doc/desktop.md) |
| Board topics, notifications, owners, and direct messages | [Communication](doc/communication.md) |
| Inspecting prompts, replies, token counts, and costs | [Model activity](doc/activity.md) |
| Proposed primitives, continuous execution, robotics, and research targets | [Language design](doc/language-design.md) |
| The minimal self-programming loop in isolation | [Abstract kernel](abstract/README.md) |
