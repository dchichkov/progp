# Articoder project feedback

- [x] **Route the failing queue regression to the editor.** Both fixture arms start from the same patch: it ignores the cancelled attempt after requeue and restart, but also rejects the current completion. With one edit each, the same recorded editor passes both suites when given the actual regression log and still fails the regression when given only a generic rejection. The report separates suite runs, edit attempts, and diagnostic deliveries. Rerun with `hy -m unittest -v test_harness_queue_evidence` ([acceptance test](test_harness_queue_evidence.hy)). This measures evidence routing, not live model improvement or latency.

- [x] **Batch pinned source excerpts.** `(inspect (context-read "sources" "file.hy" 1 20) (context-read "sources" "file.hy" 41 20))` delivers the same ordered excerpts and final answer in two recorded-provider calls instead of three. The mixed fixture checks that all four reads remain in order after a duplicate batch is rejected. **Next question:** How often would batching save a model call during a live repair?

- [ ] **Keep time to a verified repair under control.** Re-run a representative self-repair after harness changes, using the same model, power mode and CI worker count. Use `hy audit.hy RUN/activity.sqlite3 --timing` to find avoidable waits in CI, process startup and orchestration. Aim for model calls to account for most of the wait. Once they do, put stable Lisp forms and shared source before changing task details, check provider-reported cached and uncached input tokens, and favor short Lisp replies that express the exact edit. Count retries and compare end-to-end time with the same acceptance and regression tests.

- [x] **Inspect a suspended call by ID.** Use the existing simulated world to expose a read-only report with the pinned program revision, the source form at `need`, the skill contract and arguments, remaining fuel, and the last completed effect. The same report should let a person or a checked program find each candidate revision and its evaluation evidence. [Current live development proof](doc/live-development.md) · [AffrescoUI source mapping](https://github.com/RiccardoSottini/AffrescoUI/blob/e50272375b10f0ea7ab0e57abc8d1f8063c9ab2e/LISP.md) · [Glamorous Toolkit inspectors](https://book.gtoolkit.com/what-is-glamorous-toolkit--2tbpqa98apus4jnjk6bt9r8k8)
- [x] **Preview a replacement against the active skill.** Run both revisions from the same simulator checkpoint and show their results, effect traces, and check evidence. Preview on a copy of the simulator state. Promote through the existing independent evaluator and expected-revision check. A failed check or stale preview should leave the active skill available. [Daedalus draft demo](https://github.com/jeffmarder/daedalus) · [bb reload test](https://github.com/get-bb/bb/blob/main/apps/server/test/services/plugins/plugin-reload-route.test.ts)
- [x] **Recover a suspended run after process loss.** Persist a versioned checkpoint at `need` with the pinned revision, continuation state, remaining fuel, and completed simulated effects. Terminate the runtime after saving it, reopen the checkpoint, and compare the result and ordered effect trace with an uninterrupted run. The opening `tick!` should occur once. An incompatible checkpoint should fail before further effects run. [Autolith recovery](https://github.com/lambda-symbolics/autolith/blob/master/docs/guide.org#generations-and-recovery) · [Erlang release handling](https://www.erlang.org/doc/system/release_handling.html)
- [x] **Check request identity during offline replay.** Start with one synthetic live development run. Match fixture replies to the stage, model, and request fingerprint, and report a replay miss when a prompt or tool contract changes. Run effectful tools against the simulator or a test double. A regression test should cover both an exact replay and a changed request. [Sema cassettes](https://sema-lang.com/feature/cassettes)

- [x] **Why do these examples take this much Lisp?** The running world and default developer now use ordinary body sequencing. The checkpoint comparison uses two trial calls. [Examples and measured trade-offs](doc/live-development.md#how-much-lisp-does-the-proof-take)

**Working proof.** The project coder now runs its own versionable Lisp strategy. The serial coder handles a joint goal in its original loop, and the parallel coder and researcher use checked higher-order programs. The development experiment records a real Git repair by a benchmark-selected successor. The architectural review below describes its original baseline at `cbc6f1e`. [Runnable proof, measurements and remaining questions](doc/developing-the-harness.md)


| Original question | Working result and remaining question |
| --- | --- |
| Repair a list of goals with the original loop | `coder.arti` repairs the first failing leaf and rechecks the joint goal. [Recursive coder](doc/agent-plans.md) |
| Fork and choose from model-emitted Lisp | A submitted checked program can use `fork`, `pmap` and `best` with a shared call budget and a stable tie rule. [Submitted plans](doc/agent-plans.md#what-the-model-can-emit) |
| Edit the editor without repeating the repository | `(develop target judge editor fuel)` selects all three independently. `(evolve-coder! repo suite)` names the common case where they refer to the same repo. [Development loop](develop.arti) · [Self-editing example](doc/experiments.md#a-coder-edits-its-own-definition) |
| Return a usable researcher winner and keep the evidence | `discover.arti` returns the winning callable revision, search trials and fresh trials. Failed and tied candidates remain inspectable. [Developer comparison](doc/developing-the-harness.md) |
| Learn a skill during execution | A suspended checked application can run an independently tested Git revision at the missing call site and continue with its remaining fuel. The simulated action happens once. A second developer handles the next missing operation in the same process. [Run the proof](doc/live-development.md) |

The project coder’s [edit retry policy](edit-retry.arti) is also a checked program. The host owns its attempt allowance and certifies the patch. The [paired Git benchmark and offline distillation experiment](doc/live-development.md#compare-the-developers-on-other-work) exercise the same revisions on fresh tasks.

The review below records the historical baseline. The simulator now demonstrates recovery of a supported suspended call across process loss and strict replay of a synthetic Git repair. General continuation recovery, activation on physical hardware and Isaac Sim remain research directions. [Checkpoint and replay proofs](doc/live-development.md#inspect-preview-and-recover-a-checkpoint)

**Further progress on the architectural review.** The default developer now recalls milestones from Lisp data. A separately versioned witness policy decides how to establish a failing acceptance test, shares its retry program with patching, and passes its pin to forked coders. The native coder also added revision history to stored programs; submitted Git plans can use the same expression. The paired benchmark and third-task deployment exercise these changes. Broader transfer across goals, uniform editing across repository backends, and physical effects remain open. [Working proof](doc/acceptance-witness.md)

The in-memory process proof now covers stored-program application, addressed waits, review decisions, and child token allocations. A waiting review retains its pinned code while a successor serves new work. General durable process recovery and CPU/GPU accounting remain open. [Run the proof and inspect its evidence](doc/processes.md)

A checked Git plan can ask `(remaining-tokens)` and reserve a worker’s share with `(with-tokens 40 (fn [] (worker repo goal)))`. The worker’s spend is charged to its parent and unused tokens return. At the Hy boundary, `(allocate n :seconds s)` can shorten a child’s deadline. [Checked token scope](test_checked_plan_tokens.hy) · [Child deadline](test_child_wall_clock_budget.hy)

A stored program can name a checked callee with `(stored-revision "revision-id")`. Two callers retain their different results after a route change, a SQLite reopen and closing the connection. Host functions still come from the capability bindings supplied at load time. [Dependency pinning](test_prog_stored_revision.hy)

The same checked branch-search form now edits two Git forks or two stored revisions, keeps the base and returns the first passing fork on a tie. Git workers can run concurrently. SQLite edits run in input order on the owner thread with a separate context per branch. One Git fixture runs the declared acceptance module at each edited root through the opt-in `project_fixture.check-fixture` helper. [Git test and shared form](test_project_prog.hy) · [Stored-program test](test_cross_backend_branch_search.hy) · [Fixture result counts](test_fixture_checker.hy)

`project_review_trial.demo(out, recover=True)` runs the local Git trial once and records the original review checkpoint, successor activation, and restoration under the original revision in `receipt.json`. Both reviewers receive the published commit's score and apply their own pinned thresholds. Recovery remains off by default. [Git trial recovery test](test_project_review_trial_recovery.hy) · [Pinned-review regression](test_review_process_recovery.hy), which checks that the restored reviewer rejects a score of 8 while its successor accepts it.

**Next question:** Can a versioned capability pin reject a changed trial supplier before a restored review invokes it?

<a id="first-architectural-review"></a>

- [ ] **Address issues in this Articoder architectural and implementation review**

I inspected [dchichkov/progp](https://github.com/dchichkov/progp?utm_source=chatgpt.com) through GitHub, using the `main` revision [`cbc6f1e`](https://github.com/dchichkov/progp/commit/cbc6f1e3c2325b1f3a66ab26605f7e978d1c9725?utm_source=chatgpt.com) from November 28, 2026.

I used our original discussion as the design specification, rather than judging the project as a conventional coding-agent framework.

## **Executive assessment**

**There is a genuinely interesting programming-language experiment here. But the implementation is beginning to split into two projects:**

- A small Lisp-based language for operating on program spaces, with some unusually good demonstrations of self-modification.
- A considerably larger Git-based coding harness, with planning, review boards, agent identities, signed commits, mailboxes, context management, Desktop integration, and conventional CI.

The second project is not inherently bad. Much of it could eventually become useful infrastructure for the first. The concern is that **the language is increasingly being adapted to express the operations of a particular coding harness, instead of the coding harness being expressed in the language.**

That is almost the inverse of what we originally intended.

### **Progress against the original Articoder vision**

**Lisp / Hy foundation**

Implemented

**Programs and agents as manipulable values**

Implemented in restricted domains

**Runtime versioning and activation**

Working narrow prototype

**Agents modifying other agents**

Demonstrated on small benchmarks

**General program-space operations**

Fragmented across runtimes

**LLM-generated parallel harnesses**

Partial; important operations remain host-only

**Runtime debugging and continuation**

Pure-function replay only

**Continuously self-programming application**

Not yet demonstrated end to end

**Real-time development loop**

Not yet demonstrated

**Isaac / VLA / RL integration**

Design only

Qualitative assessment based on source inspection, not a freshly executed test suite.

I would **not restart the project from scratch**. There are several good ideas and working mechanisms worth preserving. But I would redirect its next development milestone toward the language kernel and continuous execution semantics, rather than add more capabilities to the project coder.

## **1. Where the project is going well**

### **1.1. The abstract&#x20;**`prog`**&#x20;kernel is excellent**

The most interesting file in the repository might also be the smallest:

[abstract/prog.hy](https://github.com/dchichkov/progp/blob/cbc6f1e3c2325b1f3a66ab26605f7e978d1c9725/abstract/prog.hy?utm_source=chatgpt.com) — 15 lines.

Its semantics are essentially:

```
(let [why (judge form)]
  (cond
    (is why None) form
    (= fuel 0)    (raise (Unsolved form why))
    True          (prog (edit form why)
                        judge edit (- fuel 1))))
```

This is an elegant counterpart to Lisp's `eval`.

- `eval` computes the value of an expression.
- `prog` searches for an expression satisfying a goal.

The judge and editor are arguments, rather than hardcoded development infrastructure.

Even better, [abstract/self_edit.hy](https://github.com/dchichkov/progp/blob/cbc6f1e3c2325b1f3a66ab26605f7e978d1c9725/abstract/self_edit.hy?utm_source=chatgpt.com) demonstrates:

```
(prog writer one-edit-goal (hy.eval writer) 1)
```

The writer edits its own representation to become a better writer.

It's a deliberately trivial experiment involving an integer literal, but **the abstraction is correct**. There is no special meta-agent framework. The same operation processes application programs and programs that process programs.

I'd elevate this from a side experiment in `abstract/` to a central organizing principle of Articoder.

### **1.2. The self-editing coder is real**

The checked-in [coder.arti](https://github.com/dchichkov/progp/blob/cbc6f1e3c2325b1f3a66ab26605f7e978d1c9725/coder.arti?utm_source=chatgpt.com) is:

```
(defagent coder [repo goal]
  (until (satisfies? repo goal)
    (if (list? goal)
      (for [part goal] (coder repo part))
      (revise! repo goal (diagnose repo)))
    (test! repo))
  repo)
```

This is very close to what we originally wanted.

The coder has a source representation, a compiler, a revision identity, and executable behavior. A model can emit a replacement definition, which the system validates and executes.

[evolve_coder.hy](https://github.com/dchichkov/progp/blob/cbc6f1e3c2325b1f3a66ab26605f7e978d1c9725/evolve_coder.hy?utm_source=chatgpt.com) goes further: a stored coder edits the repository containing its own definition, and the next iteration uses the resulting coder.

That is substantially different from the usual agent framework where an LLM has a fixed orchestration loop implemented in Python and merely changes its prompt.

**Keep this. This is the project.**

### **1.3. There is already a small empirical result**

The [experiments document](https://github.com/dchichkov/progp/blob/cbc6f1e3c2325b1f3a66ab26605f7e978d1c9725/doc/experiments.md?utm_source=chatgpt.com) describes a live experiment in which a model modified the coder's strategy for presenting failed test cases.

The incumbent used:

```
(revise! repo goal (diagnose repo))
```

The challenger used:

```
(revise! repo goal (first-failure repo))
```

Both subsequently solved two fresh repair tasks.

### **Recorded coder self-improvement experiment**

Input tokens across two fresh repair tasks

Original

**284**

Revised

**238**

Input-token reduction

# **16.2%**

Tasks solved by both

# **2/2**

Repository-reported experiment; not independently reproduced during this review.

The experimental design has several good properties: held-out tests, an incumbent-versus-challenger comparison, explicit cost accounting, and keeping the incumbent when the challenger ties.

Of course, two simple arithmetic tasks are nowhere near enough to establish general improvement. The fixture experiment, where the model replies are predetermined, also does not establish learning.

Nevertheless, this is exactly the *kind* of experiment we wanted. I'd expand it considerably.

### **1.4. Runtime deployment has a surprisingly good foundation**

[releases.hy](https://github.com/dchichkov/progp/blob/cbc6f1e3c2325b1f3a66ab26605f7e978d1c9725/releases.hy?utm_source=chatgpt.com) implements several of the original ideas correctly:

- Immutable, content-addressed revisions with ancestry.
- CI evidence associated with a particular revision and test suite.
- Transactional deployment.
- Protection against concurrent publishers overwriting one another.
- Pinned calls that retain their original implementation.
- Future calls resolving to the new implementation.
- Persistent deployment history and rollback.

In [self_release.hy](https://github.com/dchichkov/progp/blob/cbc6f1e3c2325b1f3a66ab26605f7e978d1c9725/self_release.hy?utm_source=chatgpt.com), a running program can do this:

```
(let [next (revise! self '(...))]
  (do (ci! next)
      (deploy! next)))
```

The current invocation finishes using the old implementation; subsequent invocations use the new one.

This is not just another coding harness. It is actual runtime software evolution, albeit for a very restricted language of arithmetic expressions.

The separation between candidate creation, validation and activation is particularly good.

### **1.5. Agent communication belongs in the language**

Initially, I was skeptical about how much development had gone into mailboxes, subscriptions, identities and review infrastructure.

But [abstract/mail.hy](https://github.com/dchichkov/progp/blob/cbc6f1e3c2325b1f3a66ab26605f7e978d1c9725/abstract/mail.hy?utm_source=chatgpt.com) has a rather nice abstraction:

```
(setv goals
  (where board '(goal (at _ _))))

(with [turn (subscribe! goals)]
  ...)
```

Symbolic messages, structural pattern matching, subscriptions and replayable message histories make sense in a language designed around communicating artificial programmers.

Identity also matters when agents operate concurrently: which agent produced an implementation, who requested it, who evaluated it, and which decisions were made by its supervisor.

What I'd question is the decision to implement so much of the surrounding organizational machinery before completing the language's execution and transformation semantics.

## **2. Where I think the development derailed**

### **2.1. The repository grew much faster than the language's expressive power**

I inspected the Git trees at three points in development.

### **Repository growth**

Total tracked file contents, excluding Git history

Nov 28, 00:33 UTC

**14 files**

76 KB

Nov 28, 01:36 UTC

**31 files**

142 KB

Nov 28, 20:51 UTC

**102 files**

564 KB

# **7.4× growth in about 20 hours**

The latest snapshot contains:

| Category                               | Files | Size   |
| -------------------------------------- | ----- | ------ |
| Implementation and executable examples | 51    | 310 KB |
| Tests                                  | 35    | 171 KB |
| Markdown documentation                 | 13    | 81 KB  |
| Other                                  | 3     | 1 KB   |

Growth alone is not a problem. The presence of 35 test files is encouraging.

But look at the largest implementation files:

project_agent.hy

30.0 KB

codex_tui_fixture.py

24.3 KB

agent_forms.hy

18.6 KB

releases.hy

17.6 KB

coder_context.py

15.6 KB

chat_agent.hy

11.2 KB

chat_coding.py

10.8 KB

plan_project.hy

10.3 KB

project_review\.hy

10.1 KB

programs.hy

7.8 KB

abstract/prog.hy

0.6 KB

Much of the complexity is in developing the development infrastructure, rather than in adding general program-processing semantics.

The project risks becoming **a sophisticated coding harness with Lisp-shaped interfaces**.

### **2.2. There are effectively several different Articoder languages**

This is probably my biggest technical concern.

The repository contains several distinct execution mechanisms:

| Implementation       | What it actually executes                                     |
| -------------------- | ------------------------------------------------------------- |
| `abstract/prog.hy`   | Ordinary Hy functions operating on program forms              |
| `programs.hy`        | Restricted arithmetic and revision-lifecycle expressions      |
| `agent_forms.hy`     | A custom interpreter for approved coding-agent operations     |
| `coder.hy` macros    | Native Hy definitions                                         |
| `project_forms.hy`   | A protocol for project edits and milestone proposals          |
| `plan_submission.hy` | Checked project-agent plans                                   |
| Desktop/chat forms   | Another restricted set of inspection and execution operations |

They share Lisp syntax, but they do not share a fully unified evaluation model.

Consider the beautiful example in the README:

```
(defagent parallel-coder [repo goal n]
  (best
    (parallel-map
      (fn [branch] (coder branch goal))
      (fork repo n))
    (evaluator goal)))
```

It actually runs using the host Hy macro in [parallel.hy](https://github.com/dchichkov/progp/blob/cbc6f1e3c2325b1f3a66ab26605f7e978d1c9725/parallel.hy?utm_source=chatgpt.com#L79-L84).

The checked interpreter used for model-generated agents does not support that complete expression. Its `fork` takes one operand, and it does not expose general `fn`, `parallel-map` or `best` operations.

So there is a distinction between:

- Articoder programs the project developers can write.
- Articoder programs the agents can generate and execute.

**Those ought to be the same language.**

The project itself recognizes this issue in [TODO.md](https://github.com/dchichkov/progp/blob/cbc6f1e3c2325b1f3a66ab26605f7e978d1c9725/TODO.md?utm_source=chatgpt.com). I'd make resolving it the highest-priority language milestone.

### **2.3.&#x20;**`defagent`**&#x20;is not sufficiently general**

Look at [agent_forms.hy](https://github.com/dchichkov/progp/blob/cbc6f1e3c2325b1f3a66ab26605f7e978d1c9725/agent_forms.hy?utm_source=chatgpt.com).

The checked compiler has accumulated special cases for:

```
(todo)
(guidelines)
(progress)
(supervisor)
(mail)
(issues)
(resolve! ...)
(evolve-coder! ...)
```

Some of these are useful operations. But the compiler also imposes rather domain-specific restrictions:

- The first argument of an agent must be named `repo`.
- It must receive a particular dictionary-shaped repository.
- An agent must return a repository.
- The `coder` signature is explicitly special-cased.
- `agent-at` specifically recognizes `'coder`.
- Iteration, conditionals and function application have restricted forms.

These are restrictions imposed by the particular development harness.

Why shouldn't the following be valid Articoder?

```
(defagent critic [program observations]
  (diagnose program observations))
```

Or:

```
(defagent optimizer [agent benchmark]
  (best
    (map improve (fork agent 32))
    benchmark))
```

Or simply:

```
(defagent researcher [goal]
  (create-repository goal))
```

The first-class value abstraction is getting compromised by the assumptions of the initial clamp-repair experiment.

An agent that processes an agent should not need to pretend that its input is a repository.

### **2.4. The programming language is starting to resemble an RPC protocol**

There is a significant conceptual difference between an LLM emitting this:

```
(edits
  (replace "programs.hy"
    "old source text"
    "new source text"))
```

And an LLM emitting this:

```
(revise program
  (replace-subtree path old-form new-form))
```

The former is a conventional file-editing API expressed in S-expressions.

The latter operates directly on programs as language objects.

[project_forms.hy](https://github.com/dchichkov/progp/blob/cbc6f1e3c2325b1f3a66ab26605f7e978d1c9725/project_forms.hy?utm_source=chatgpt.com) implements the first approach, including exact textual anchors, path validation and source replacement.

Meanwhile, `releases.hy` already implements something closer to the second approach: structural diffs and guarded subtree replacement. Unfortunately, those mechanisms are not uniformly accessible to the agents.

For ordinary Python files, textual patches are perfectly reasonable. But they shouldn't become Articoder's primary model of program transformation.

### **2.5. The project coder is the very thing we wanted to eliminate**

Look at [project_agent.hy, lines 324–343](https://github.com/dchichkov/progp/blob/cbc6f1e3c2325b1f3a66ab26605f7e978d1c9725/project_agent.hy?utm_source=chatgpt.com#L324-L343).

The project coder is expressed using `defagent`, which superficially looks good.

But it is a host Hy function built around large, fixed helpers:

```
(baseline! ...)
(choose-milestone ...)
(prove-gap! ...)
(verified-patch! ...)
(critique ...)
```

Those helpers implement the bulk of the development process.

The outer workflow is still:

\#chatgpt-mermaid-\_r_1p6o\_{font-family:-apple-system,"system-ui","Segoe UI",sans-serif;font-size:14px;fill:rgb(26, 28, 31);}@keyframes edge-animation-frame{from{stroke-dashoffset:0;}}@keyframes dash{to{stroke-dashoffset:0;}}#chatgpt-mermaid-\_r_1p6o\_ .edge-animation-slow{stroke-dasharray:9,5!important;stroke-dashoffset:900;animation:dash 50s linear infinite;stroke-linecap:round;}#chatgpt-mermaid-\_r_1p6o\_ .edge-animation-fast{stroke-dasharray:9,5!important;stroke-dashoffset:900;animation:dash 20s linear infinite;stroke-linecap:round;}#chatgpt-mermaid-\_r_1p6o\_ .error-icon{fill:rgba(255, 255, 255, 0.9607843137254902);}#chatgpt-mermaid-\_r_1p6o\_ .error-text{fill:rgb(26, 28, 31);stroke:rgb(26, 28, 31);}#chatgpt-mermaid-\_r_1p6o\_ .edge-thickness-normal{stroke-width:1px;}#chatgpt-mermaid-\_r_1p6o\_ .edge-thickness-thick{stroke-width:3.5px;}#chatgpt-mermaid-\_r_1p6o\_ .edge-pattern-solid{stroke-dasharray:0;}#chatgpt-mermaid-\_r_1p6o\_ .edge-thickness-invisible{stroke-width:0;fill:none;}#chatgpt-mermaid-\_r_1p6o\_ .edge-pattern-dashed{stroke-dasharray:3;}#chatgpt-mermaid-\_r_1p6o\_ .edge-pattern-dotted{stroke-dasharray:2;}#chatgpt-mermaid-\_r_1p6o\_ .marker{fill:rgba(26, 28, 30, 0.49411764705882355);stroke:rgba(26, 28, 30, 0.49411764705882355);}#chatgpt-mermaid-\_r_1p6o\_ .marker.cross{stroke:rgba(26, 28, 30, 0.49411764705882355);}#chatgpt-mermaid-\_r_1p6o\_ svg{font-family:-apple-system,"system-ui","Segoe UI",sans-serif;font-size:14px;}#chatgpt-mermaid-\_r_1p6o\_ p{margin:0;}#chatgpt-mermaid-\_r_1p6o\_ .label{font-family:-apple-system,"system-ui","Segoe UI",sans-serif;color:rgb(26, 28, 31);}#chatgpt-mermaid-\_r_1p6o\_ .cluster-label text{fill:rgb(26, 28, 31);}#chatgpt-mermaid-\_r_1p6o\_ .cluster-label span{color:rgb(26, 28, 31);}#chatgpt-mermaid-\_r_1p6o\_ .cluster-label span p{background-color:transparent;}#chatgpt-mermaid-\_r_1p6o\_ .label text,#chatgpt-mermaid-\_r_1p6o\_ span{fill:rgb(26, 28, 31);color:rgb(26, 28, 31);}#chatgpt-mermaid-\_r_1p6o\_ .node rect,#chatgpt-mermaid-\_r_1p6o\_ .node circle,#chatgpt-mermaid-\_r_1p6o\_ .node ellipse,#chatgpt-mermaid-\_r_1p6o\_ .node polygon,#chatgpt-mermaid-\_r_1p6o\_ .node path{fill:rgb(224, 237, 254);stroke:rgb(83, 154, 248);stroke-width:1px;}#chatgpt-mermaid-\_r_1p6o\_ .rough-node .label text,#chatgpt-mermaid-\_r_1p6o\_ .node .label text,#chatgpt-mermaid-\_r_1p6o\_ .image-shape .label,#chatgpt-mermaid-\_r_1p6o\_ .icon-shape .label{text-anchor:middle;}#chatgpt-mermaid-\_r_1p6o\_ .node .katex path{fill:#000;stroke:#000;stroke-width:1px;}#chatgpt-mermaid-\_r_1p6o\_ .rough-node .label,#chatgpt-mermaid-\_r_1p6o\_ .node .label,#chatgpt-mermaid-\_r_1p6o\_ .image-shape .label,#chatgpt-mermaid-\_r_1p6o\_ .icon-shape .label{text-align:center;}#chatgpt-mermaid-\_r_1p6o\_ .node.clickable{cursor:pointer;}#chatgpt-mermaid-\_r_1p6o\_ .root .anchor path{fill:rgba(26, 28, 30, 0.49411764705882355)!important;stroke-width:0;stroke:rgba(26, 28, 30, 0.49411764705882355);}#chatgpt-mermaid-\_r_1p6o\_ .arrowheadPath{fill:rgba(26, 28, 30, 0.49411764705882355);}#chatgpt-mermaid-\_r_1p6o\_ .edgePath .path{stroke:rgba(26, 28, 30, 0.49411764705882355);stroke-width:1px;}#chatgpt-mermaid-\_r_1p6o\_ .flowchart-link{stroke:rgba(26, 28, 30, 0.49411764705882355);fill:none;}#chatgpt-mermaid-\_r_1p6o\_ .edgeLabel{background-color:rgb(255, 255, 255);text-align:center;}#chatgpt-mermaid-\_r_1p6o\_ .edgeLabel p{background-color:rgb(255, 255, 255);}#chatgpt-mermaid-\_r_1p6o\_ .edgeLabel rect{opacity:0.5;background-color:rgb(255, 255, 255);fill:rgb(255, 255, 255);}#chatgpt-mermaid-\_r_1p6o\_ .labelBkg{background-color:rgba(255, 255, 255, 0.5);}#chatgpt-mermaid-\_r_1p6o\_ .cluster rect{fill:rgba(255, 255, 255, 0.9607843137254902);stroke:rgba(26, 28, 31, 0.08);stroke-width:1px;}#chatgpt-mermaid-\_r_1p6o\_ .cluster text{fill:rgb(26, 28, 31);}#chatgpt-mermaid-\_r_1p6o\_ .cluster span{color:rgb(26, 28, 31);}#chatgpt-mermaid-\_r_1p6o\_ div.mermaidTooltip{position:absolute;text-align:center;max-width:200px;padding:2px;font-family:-apple-system,"system-ui","Segoe UI",sans-serif;font-size:12px;background:rgba(255, 255, 255, 0.9607843137254902);border:1px solid rgba(26, 28, 31, 0.08);border-radius:2px;pointer-events:none;z-index:100;}#chatgpt-mermaid-\_r_1p6o\_ .flowchartTitleText{text-anchor:middle;font-size:18px;fill:rgb(26, 28, 31);}#chatgpt-mermaid-\_r_1p6o\_ rect.text{fill:none;stroke-width:0;}#chatgpt-mermaid-\_r_1p6o\_ .icon-shape,#chatgpt-mermaid-\_r_1p6o\_ .image-shape{background-color:rgb(255, 255, 255);text-align:center;}#chatgpt-mermaid-\_r_1p6o\_ .icon-shape p,#chatgpt-mermaid-\_r_1p6o\_ .image-shape p{background-color:rgb(255, 255, 255);padding:2px;}#chatgpt-mermaid-\_r_1p6o\_ .icon-shape .label rect,#chatgpt-mermaid-\_r_1p6o\_ .image-shape .label rect{opacity:0.5;background-color:rgb(255, 255, 255);fill:rgb(255, 255, 255);}#chatgpt-mermaid-\_r_1p6o\_ .label-icon{display:inline-block;height:1em;overflow:visible;vertical-align:-0.125em;}#chatgpt-mermaid-\_r_1p6o\_ .node .label-icon path{fill:currentColor;stroke:revert;stroke-width:revert;}#chatgpt-mermaid-\_r_1p6o\_ .node .neo-node{stroke:rgb(83, 154, 248);}#chatgpt-mermaid-\_r_1p6o\_ [data-look="neo"].node rect,#chatgpt-mermaid-\_r_1p6o\_ [data-look="neo"].cluster rect,#chatgpt-mermaid-\_r_1p6o\_ [data-look="neo"].node polygon{stroke:url(#chatgpt-mermaid-\_r_1p6o\_-gradient);filter:drop-shadow( 1px 2px 2px rgba(185,185,185,1));}#chatgpt-mermaid-\_r_1p6o\_ [data-look="neo"].swimlane.cluster rect{filter:none;}#chatgpt-mermaid-\_r_1p6o\_ [data-look="neo"].node path{stroke:url(#chatgpt-mermaid-\_r_1p6o\_-gradient);stroke-width:1px;}#chatgpt-mermaid-\_r_1p6o\_ [data-look="neo"].node .outer-path{filter:drop-shadow( 1px 2px 2px rgba(185,185,185,1));}#chatgpt-mermaid-\_r_1p6o\_ [data-look="neo"].node .neo-line path{stroke:rgb(83, 154, 248);filter:none;}#chatgpt-mermaid-\_r_1p6o\_ [data-look="neo"].node circle{stroke:url(#chatgpt-mermaid-\_r_1p6o\_-gradient);filter:drop-shadow( 1px 2px 2px rgba(185,185,185,1));}#chatgpt-mermaid-\_r_1p6o\_ [data-look="neo"].node circle .state-start{fill:#000000;}#chatgpt-mermaid-\_r_1p6o\_ [data-look="neo"].icon-shape .icon{fill:url(#chatgpt-mermaid-\_r_1p6o\_-gradient);filter:drop-shadow( 1px 2px 2px rgba(185,185,185,1));}#chatgpt-mermaid-\_r_1p6o\_ [data-look="neo"].icon-shape .icon-neo path{stroke:url(#chatgpt-mermaid-\_r_1p6o\_-gradient);filter:drop-shadow( 1px 2px 2px rgba(185,185,185,1));}#chatgpt-mermaid-\_r_1p6o\_ .node text{font-size:14px;font-weight:600;letter-spacing:normal;fill:rgb(65, 65, 65);}#chatgpt-mermaid-\_r_1p6o\_ .edgeLabels text{font-size:13px;font-weight:600;letter-spacing:-0.08px;fill:rgb(65, 65, 65);}#chatgpt-mermaid-\_r_1p6o\_ .node tspan[font-weight="normal"],#chatgpt-mermaid-\_r_1p6o\_ .edgeLabels tspan[font-weight="normal"]{font-weight:600;}#chatgpt-mermaid-\_r_1p6o\_ .edgeLabel .label rect{opacity:1;rx:13px;ry:13px;fill:rgb(252, 252, 252);stroke:rgb(219, 219, 219);stroke-width:1px;}#chatgpt-mermaid-\_r_1p6o\_ .node rect,#chatgpt-mermaid-\_r_1p6o\_ .node circle,#chatgpt-mermaid-\_r_1p6o\_ .node ellipse,#chatgpt-mermaid-\_r_1p6o\_ .node polygon,#chatgpt-mermaid-\_r_1p6o\_ .node path{fill:rgb(243, 243, 243);stroke:rgba(0, 0, 0, 0.1);stroke-width:1px;}#chatgpt-mermaid-\_r_1p6o\_ .node rect{rx:16px;ry:16px;}#chatgpt-mermaid-\_r_1p6o\_ .mermaid-decision .label-container{fill:rgb(249, 249, 249);stroke:rgb(219, 219, 219);stroke-dasharray:2,2;}#chatgpt-mermaid-\_r_1p6o\_ .edgePaths .flowchart-link{stroke:rgba(26, 28, 30, 0.494);stroke-width:1px;stroke-linecap:round;stroke-linejoin:round;}#chatgpt-mermaid-\_r_1p6o\_ .marker{fill:rgba(26, 28, 30, 0.494);stroke:rgba(26, 28, 30, 0.494);}#chatgpt-mermaid-\_r_1p6o\_ :root{--mermaid-font-family:-apple-system,"system-ui","Segoe UI",sans-serif;}Create Git checkoutRun baseline CIChoose milestoneGenerate acceptance testReproduce missing behaviorGenerate source patchAcceptance CIRegression CIReviewPublish Git branch

This is a well-structured traditional software development cycle.

It is not a compact, runtime development operation.

Furthermore, the documentation explicitly says that to run a reviewed change to the project driver itself, one must launch the driver from a checkout containing that change.

That is precisely the conventional deploy cycle we wanted to move beyond.

## **3. The original real-time motivation is getting lost**

Remember where this project started: a running robot encounters a missing capability, generates it, installs it and continues its activity.

The current system has two very different development paths.

### **Small arithmetic-repair experiment**

Failure evidence → LLM → Lisp expression → Local evaluation

# **1.19 s**

Fastest model request in the recorded parallel median experiment

### **Project development harness**

Checkout → Planning → Tests → Model calls → Full CI → Review → Git branch

No comparable end-to-end real-time latency benchmark found.

The second path is unlikely to become suitable for conversational real-time adaptation without substantial restructuring.

Some specific design decisions increase latency:

| Current design                                                 | Implication                                 |
| -------------------------------------------------------------- | ------------------------------------------- |
| Ephemeral `codex exec` process for each proposal               | Repeated process and session initialization |
| Fresh Git repositories for project forks                       | Checkout and filesystem overhead            |
| Separate model turns for planning, testing, editing and review | Serialized inference latency                |
| Model calls to confirm or compact large contexts               | Additional round trips                      |
| Full regression CI before publishing                           | Global validation on the synchronous path   |
| Publication to a review branch                                 | Publication is not live activation          |

Sources: [subscription.py](https://github.com/dchichkov/progp/blob/cbc6f1e3c2325b1f3a66ab26605f7e978d1c9725/subscription.py?utm_source=chatgpt.com), [project_agent.hy](https://github.com/dchichkov/progp/blob/cbc6f1e3c2325b1f3a66ab26605f7e978d1c9725/project_agent.hy?utm_source=chatgpt.com), [plan_project.hy](https://github.com/dchichkov/progp/blob/cbc6f1e3c2325b1f3a66ab26605f7e978d1c9725/plan_project.hy?utm_source=chatgpt.com).

These decisions are defensible for autonomous software engineering. They are poorly aligned with low-latency, continuously self-programming systems.

There is no demonstrated persistent, warm development process integrated with a running application, other than the small arithmetic lifecycle examples.

I'd introduce **synthesis-to-activation latency** as a primary project metric immediately.

Not just tokens. Not just successful tests. The time between a running application discovering a deficiency and acquiring a validated replacement capability.

## **4. Important operations that are still missing**

Here's how I would assess the proposed elementary operations against the implementation.

| Operation                           | Actual status                                                     |
| ----------------------------------- | ----------------------------------------------------------------- |
| Create repository                   | Host implementation; not a general checked-language constructor   |
| Fork repository                     | Implemented for particular repository types                       |
| Fork arbitrary program or agent     | Partial, through host experiments                                 |
| Transform program                   | Implemented through several incompatible mechanisms               |
| Transform agent                     | Implemented for restricted coder definitions                      |
| Compose agents                      | Implemented, but constrained signatures                           |
| Execute arbitrary revision          | Restricted program and agent interpreters                         |
| Inspect running execution           | Work status, activity and evidence; not general execution frames  |
| Debug                               | Failure diagnosis and repair, rather than a programmable debugger |
| Suspend and resume                  | Call-entry replay of pure integer functions                       |
| Structural diff                     | Implemented                                                       |
| Structural merge                    | Preview implemented; general multi-parent revision merge missing  |
| Evaluate                            | Implemented for several fixed evaluator designs                   |
| Parallel search                     | Host implementation; limited language-level exposure              |
| Runtime activation                  | Implemented in the scalar-program store                           |
| Runtime activation of a new harness | Demonstrated by iteration in a narrow experiment, not generalized |
| First-class environments            | Not generally implemented                                         |
| Train / distill policies            | Proposed only                                                     |

The encouraging part is that almost every operation has at least some conceptual or experimental foothold.

The discouraging part is that they haven't yet become a coherent set of language primitives.

### **The continuation problem**

The current [suspend_repair_resume.hy](https://github.com/dchichkov/progp/blob/cbc6f1e3c2325b1f3a66ab26605f7e978d1c9725/suspend_repair_resume.hy?utm_source=chatgpt.com) demo is more accurately described as:

```
(save revision arguments)
(execute original arguments)
(commit deterministic-repair)
(execute replacement arguments)
(deploy replacement)
```

It saves arguments at function entry. It doesn't suspend a running computation in the middle of execution.

It also explicitly commits a predetermined correction, rather than invoking a synthesis agent upon encountering the failure.

The documentation is fairly candid about this. Still, the distinction matters enormously for the original research goal.

We haven't yet implemented something like:

```
(defn task [world]
  (setv object (observe world))
  (perform-first-action world)
  (missing-skill object)
  (perform-next-action world))
```

Where `missing-skill` causes synthesis while the surrounding task remains alive, then continues without repeating `perform-first-action`.

That should be one of the next acceptance tests.

## **5. The version-control system needs unification**

There are currently at least three representations of versioned computation:

**In-memory repository**

Scalar repair examples, Python dictionaries, revision history lists

**SQLite revision store**

Stored Lisp definitions, ancestry, evaluation evidence, active deployment routes

**Git-backed project repository**

Files, commits, signed identities, standalone checkouts, published branches

Again, these are useful independently. The issue is that each has different operational semantics.

For example, [parallel.hy](https://github.com/dchichkov/progp/blob/cbc6f1e3c2325b1f3a66ab26605f7e978d1c9725/parallel.hy?utm_source=chatgpt.com#L23-L36) forks a repository by copying its history and configuring a new worker.

[plan_project.hy](https://github.com/dchichkov/progp/blob/cbc6f1e3c2325b1f3a66ab26605f7e978d1c9725/plan_project.hy?utm_source=chatgpt.com#L33-L43) forks a repository by creating an independent Git repository and checking out a commit.

The SQLite store supports revisions and ancestry but represents only one parent per revision. Its structural merge operation previews the result without actually committing a merged revision.

This is not yet the elementary, cheap, uniform `fork` operation we envisioned.

I would introduce a single logical model:

```
(repository)
(version repo)
(fork repo)
(commit! repo program)
(diff revision-a revision-b)
(merge revision-a revision-b)
```

With a common interface over storage backends.

A repository might be stored in memory, SQLite, Git, or some future Scion-like store. That should be largely transparent to a program consuming the repository.

And program identity should eventually cover dependencies, not just its own source and ancestry. Otherwise, a stored program may behave differently when one of its host implementations changes.

## **6. Specific implementation issues I'd address**

These are more concrete findings from reading the source.

| Priority | Finding                                                                                                                                          |
| -------- | ------------------------------------------------------------------------------------------------------------------------------------------------ |
| High     | Model-generated harnesses cannot express the full parallel-search example in the README.                                                         |
| High     | The checked agent compiler is becoming a large collection of domain-specific special cases.                                                      |
| High     | Project CI explicitly requires macOS `sandbox-exec`; this conflicts with the intended Linux/GPU/Isaac deployment environment.                    |
| High     | The project coder cannot generally hot-replace its own development machinery.                                                                    |
| High     | The resume mechanism only supports pure function invocation replay, not ongoing tasks.                                                           |
| Medium   | Parallel scalar search is limited to the configured pool of three workers in the example.                                                        |
| Medium   | The researcher compares small, fixed task sets and lacks repeated statistical evaluation.                                                        |
| Medium   | The scalar reader and checked agent reader have fixed source-size and grammar restrictions that will limit more expressive synthesized programs. |
| Medium   | The model is prompted to emit Lisp and then locally validated; grammar-constrained decoding has not been implemented.                            |
| Medium   | There is no published unified language specification or conformance suite across the different evaluators.                                       |

The Linux compatibility issue is especially concrete. [project_ci.hy, lines 23–26](https://github.com/dchichkov/progp/blob/cbc6f1e3c2325b1f3a66ab26605f7e978d1c9725/project_ci.hy?utm_source=chatgpt.com#L23-L26) contains:

```
(when (!= sys.platform "darwin")
  (raise (RuntimeError
    "Project CI currently requires macOS sandbox-exec.")))
```

This should become a pluggable execution backend rather than a platform requirement embedded in the semantics of project evaluation.

There is also a bootstrapping verification issue: the project coder can generate an acceptance test and then generate the implementation that passes it. Freezing the test before editing is good practice, but it doesn't make the test an independent specification of the intended behavior.

For self-improvement research, the system needs evaluators that the candidate agent cannot modify, along with independently defined held-out tasks.

Similarly, runtime deployment currently checks whether the nominated suite passed. A more general runtime should also establish that the suite is authorized and sufficiently strong for that environment.

## **7. Where the divergence happened in the commit history**

I would roughly divide the development into five phases.

1. **Initial language experiments — November 28, 00:33 UTC**

   [`befc897`](https://github.com/dchichkov/progp/commit/befc897204ca9a569550f9ef2f95e466127e103c?utm_source=chatgpt.com)

   Small Hy prototype, repair, parallel search, coder evolution and releases. Good alignment with the initial goals.
2. **Project bootstrapping — 01:10 UTC**

   [`a382536`](https://github.com/dchichkov/progp/commit/a382536cbd4da395ebc8a42d5c3776a0a3ba4fd4?utm_source=chatgpt.com)

   The project starts developing milestones from versioned documents. Useful, but begins shifting attention toward conventional software engineering infrastructure.
3. **Minimal self-programming kernel — 01:36 UTC**

   [`322de8d`](https://github.com/dchichkov/progp/commit/322de8d6271c29d0a4da40f15fff26533879c64b?utm_source=chatgpt.com)

   Adds the abstract `prog` recurrence and self-editing example. One of the strongest conceptual developments.
4. **Communication, revision inspection, Desktop — 03:07–06:04 UTC**

   [`39a8c35`](https://github.com/dchichkov/progp/commit/39a8c35853652ffc59e99fb099f622d1ba959a3d?utm_source=chatgpt.com) through [`fe34df3`](https://github.com/dchichkov/progp/commit/fe34df3e86f2399bfd16255179b3349df84ecf1d?utm_source=chatgpt.com)

   Durable mail, review roles, activity journals, checkpoint replay, structural edits and Desktop integration. Some are valuable language capabilities; others are increasingly application-specific.
5. **Multi-agent software organization — 18:29–20:51 UTC**

   [`8f34897`](https://github.com/dchichkov/progp/commit/8f34897b67c40b47e0ab7239a44a957b7dcb6ea1?utm_source=chatgpt.com) through [`cbc6f1e`](https://github.com/dchichkov/progp/commit/cbc6f1e3c2325b1f3a66ab26605f7e978d1c9725?utm_source=chatgpt.com)

   Recursive coders, ownership, delegated workers, signed work updates, private blockers, supervisor decisions, TODO editing and progress reporting dominate the recent work.

I wouldn't call any particular commit a disaster.

The problem looks cumulative: the agents implementing the language began encountering problems in their own collaborative software development process and responded by building infrastructure to solve those problems.

That's a potentially interesting example of self-programming in itself. But the optimization objective seems to have become **improving the ongoing project-development process**, rather than discovering the smallest set of language primitives necessary to express such a process.

Those are different objectives.

## **8. What I would do architecturally**

I would separate the project into three layers.

### **Articoder programs**

Coding harnesses · researchers · supervisors · robots · learning pipelines

Ordinary programs written in Articoder, all inspectable and transformable.

### **Articoder language kernel**

eval / apply

prog / synthesize

fork / merge

inspect / trace

execute / suspend

resume / activate

evaluate / compare

spawn / communicate

Uniform semantics for programs, agents, repositories and executions.

### **Host infrastructure**

Hy / Python · SQLite · Git · model providers · distributed compute · sandboxing · PyTorch · Isaac

Trusted execution, scheduling, persistence and external capabilities.

Currently, much of the upper layer is embedded in the middle layer as interpreter special cases.

I would move it back out.

For example, `(todo)` and `(guidelines)` don't need to be fundamental language instructions. They can be ordinary Articoder functions operating on a repository.

Likewise, supervisor-based blocker resolution can be expressed as a program using message passing, pattern matching, repository operations and continuations. We shouldn't have to modify the interpreter every time we discover a new organizational workflow.

The test of whether something belongs in the kernel is:

**Does it express a general operation on computation, or is it a particular strategy for developing software?**

## **9. What Articoder itself should be able to express**

I'd return to the original examples as executable language conformance targets.

The following is proposed syntax, not functionality I found implemented.

### **A general coding harness**

```
(defagent coder [program goal]
  (prog program
        (judge goal)
        (editor)
        (budget)))
```

### **A parallel coding harness**

```
(defagent parallel-coder [program goal n]
  (best
    (pmap
      (fn [p] (coder p goal))
      (fork program n))
    (judge goal)))
```

### **An agent that improves a coding harness**

```
(defagent researcher [agent benchmark]
  (parallel-coder agent benchmark 128))
```

Notice that the third example does not need a special `evolve-coder!` operation.

Improving an agent should be an ordinary instance of improving a program.

### **A continuously executing application**

```
(defagent live [program environment]
  (execute program environment
    :on-missing
      (fn [execution goal]
        (resume! execution
          (coder (subject execution) goal)))))
```

### **A continuously evolving harness**

```
(concurrently
  (live application world)

  (forever
    (activate!
      (researcher coder development-benchmark))))
```

The interesting thing is not whether these exact forms are the final syntax. It is whether they can become actual executable Articoder, emitted by an LLM, with no application-specific additions to the compiler.

That would establish much more than another successful clamp repair.

## **10. Recommended next development milestones**

I would temporarily stop feature development on Desktop, organizational workflows, additional mailbox functionality, and Git review infrastructure.

Not remove those features. Just stop expanding them until the language catches up.

P0

**Unify evaluation**

Use one checked execution model for application programs, coders, researchers and supervisors. Eliminate restrictions requiring all agents to accept and return repositories.

P0

**Make programs first-class**

Expose source, revision, structural editing, callable revisions and transformation operations uniformly.

P0

**Implement general parallelism**

Make fork, parallel-map, evaluation and selection available to model-generated programs.

P0

**Implement synthesis breaks**

A live computation encounters an unresolved operation, calls a developer, installs the result and continues.

P1

**Make deployment uniform**

Apply the existing revision-pinning and atomic activation mechanisms to arbitrary skills and agent definitions.

P1

**Express the project coder in Articoder**

Move the development strategy out of fixed host helpers and into a transformable language program.

P1

**Expand research benchmarks**

Evaluate harnesses on substantial held-out repair tasks at equal compute budgets, with repeated trials.

P1

**Measure latency**

Record time to first valid implementation, time to activation, critical-path model calls and runtime overhead.

P2

**Introduce learning backends**

Allow optimization to return code, model-backed implementations or trained neural policies.

P2

**Introduce Isaac Sim**

Demonstrate a running environment acquiring, retaining and improving new capabilities.

I think the most revealing immediate experiment would be a **small stateful simulated world**, not another software repository.

It need not involve Isaac yet. A grid world, a simple physics environment, or even a stateful counter with non-repeatable actions would suffice.

The application starts with deliberately incomplete code. It encounters a missing skill. The runtime invokes an Articoder developer. The new implementation becomes active. The original application continues. Then the developer itself is replaced with a version discovered through benchmark-driven improvement.

All without terminating the application process.

That one experiment would exercise practically every important idea in our original discussion.

## **11. Research benchmarks that would actually differentiate Articoder**

I particularly want to preserve the idea of **harness expressivity as a measurable property of the language**.

| Benchmark                                                       | What it establishes                         |
| --------------------------------------------------------------- | ------------------------------------------- |
| Serial coding harness in approximately 10 lines                 | Basic program-processing expressivity       |
| Best-of-128 parallel harness in approximately 10 lines          | Composable search and inexpensive branching |
| Researcher improving a harness                                  | Higher-order programmability                |
| LLM emits a new harness not anticipated by the implementer      | Generality of the language                  |
| Hot replacement during a live execution                         | Runtime deployment semantics                |
| Missing function synthesized without restarting its caller      | Just-in-time program acquisition            |
| Recovery after partially completed environment actions          | Continuation and effect semantics           |
| Replacing an expensive model call with a cheaper implementation | Procedural consolidation                    |
| Eureka-style RL search expressed in Articoder                   | Generalization beyond source code           |

These should be compared with equivalent ordinary Python implementations. Count the orchestration tokens, custom helpers, required runtime primitives, wall-clock latency, compute expenditure and task success.

Otherwise, it's too easy to achieve an impressive five-line harness by hiding the entire algorithm inside a primitive called `develop!`.

## **12. Verification limitations**

This was a source-level architectural and implementation review using the GitHub connector. I inspected the core interpreters, project development machinery, revision store, selected tests, documentation, repository trees, and commit history.

I could not independently execute the full suite: direct GitHub cloning from my local execution environment failed due to DNS/network restrictions, and Hy was not installed there. GitHub also reported zero Actions workflow runs for this repository, so I had no hosted CI results to independently validate the latest revision.

There are additional experimental branches that I did not review exhaustively. No repository files, branches or issues were modified during this review.

Consequently, references to working experiments describe the checked-in implementation and repository-reported results, not a fresh successful execution by me.

## **Overall conclusion**

I think the project is worth continuing, and it has progressed considerably for its age.

My subjective assessment:

| Dimension                                                | Assessment |
| -------------------------------------------------------- | ---------- |
| Original research idea                                   | 9/10       |
| Initial abstract kernel                                  | 9/10       |
| Revision and deployment foundations                      | 8/10       |
| Experimental methodology                                 | 7/10       |
| Coherence of language semantics                          | 4/10       |
| Alignment of recent development with original motivation | 5/10       |
| Real-time self-programming                               | 3/10       |

The most promising parts are `abstract/prog.hy`, `abstract/self_edit.hy`, the stored agent definitions, and the runtime revision/deployment mechanism.

The most concerning part is the expanding custom compiler for a particular coding workflow.

I'd put a new instruction at the top of the project's development guidance:

> **Articoder is not a coding harness. Articoder is a language in which coding harnesses can be expressed, executed, inspected, modified and deployed. Prefer adding general language primitives over adding specialized development workflows. Every new primitive should make multiple existing programs simpler.**

And I'd adopt one additional rule: **the complexity of the language kernel should grow more slowly than the diversity of programs it can express.**

That is what would make Articoder interesting as a programming language, rather than merely another agent framework.


Yes. And perhaps `Prog`**&#x20;should be the only new fundamental computational type in Articoder.** Agents, coding harnesses, debuggers, planners, evaluators and development pipelines are all instances of `Prog`.

Just as Lisp builds much of its expressive power around symbolic expressions and lists, Articoder could build around **executable, inspectable, transformable programs**.

## **1. Programs operating on programs**

Abstractly, an ordinary program is:

\\[ P:X\rightarrow Y \\]

A coder is:

\\[ C:\mathrm{Prog}\rightarrow\mathrm{Prog} \\]

An evaluator is:

\\[ J:\mathrm{Prog}\rightarrow\mathrm{Evidence} \\]

A researcher is:

\\[ R:(\mathrm{Prog},\mathrm{Prog})\rightarrow\mathrm{Prog} \\]

It takes a coder and an evaluator and produces a better coder.

But all four are themselves of type `Prog`.

Consequently, there is no fundamental distinction between a researcher, a programmer and an application. The distinction is in what they consume and produce.

## **2. A&#x20;**`Prog`**&#x20;is more than a function**

An ordinary Python function is primarily something callable.

An Articoder program should be something we can operate upon:

```
(run p args)
(source p)
(fork p)
(diff p q)
(merge p q)
(history p)
(trace p)
```

Its implementation might be Lisp, Python, neural network weights, an LLM invocation, or a composition of other programs.

I'd distinguish the immutable program value from the mutable reference selecting which version is currently active. This allows us to modify a running system without destroying the identity of previous implementations.

## **3. Development is itself a&#x20;**`Prog`

We can define the simplest development process in the language:

```
(defprog develop [p judge edit]
  (let [evidence (judge p)]
    (if (accepted? evidence)
        p
        (develop (edit p evidence) judge edit))))
```

Now we can develop an application:

```
(develop application tests coder)
```

Develop the coder:

```
(develop coder coding-benchmark coder)
```

Develop the development process:

```
(develop develop development-benchmark coder)
```

Develop the evaluator:

```
(develop tests evaluation-benchmark coder)
```

**Nothing changes in the development mechanism when we move between these levels.**

There is no need for a separate type called `MetaAgent`.

The LLM itself could be wrapped in a `Prog` that provides the initial transformation capability.

## **4. A self-deploying program**

Suppose a program contains named subprograms:

```
(defprog system
  (defprog application ...)
  (defprog develop ...)
  (defprog judge ...)
  (defprog edit ...)
  (defprog next-goal ...))
```

We could express continuous self-development as:

```
(forever
  (let [p (active system)]
    (activate! system
      ((p 'develop) p ((p 'next-goal) p)))))
```

The development program acts on the program that contains it.

After activation, the next iteration uses the newly developed implementation of `develop`, which may differ from the previous one.

The developer is not outside the program space. It is one of the programs being developed.

## **5. Repositories might simply be composite programs**

Perhaps even `Repository` does not need to be a fundamental type.

A repository could be a composite `Prog` containing other programs and a namespace.

```
(defprog robot
  (defprog vision ...)
  (defprog grasp ...)
  (defprog navigate ...)
  (defprog developer ...))
```

Then:

```
(fork robot)
(fork (robot 'vision))
(fork (robot 'developer))
```

All three are the same operation at different levels of composition.

A repository, a module, a function, an agent and a complete development system could have uniform versioning and transformation semantics.

## **6. How much of the language can be derived?**

I would explore a very small set of primitives:

| Primitive            | Meaning                                    |
| -------------------- | ------------------------------------------ |
| `prog`               | Construct a program value                  |
| `run`                | Execute a program                          |
| `source`             | Obtain its representation                  |
| `fork`               | Create an independent developmental branch |
| `commit`             | Record a successor revision                |
| `activate!`          | Change which revision is executed          |
| `llm`                | Perform model-backed inference             |
| `observe`            | Obtain execution evidence                  |
| `suspend` / `resume` | Manipulate ongoing execution               |
| `spawn` / `await`    | Concurrent execution                       |

Ordinary Lisp supplies the remaining computational semantics. External environments and effects would still require host capabilities and an execution substrate.

Agents could be defined in Articoder. Coding harnesses could be defined in Articoder. CI/CD policies could be defined in Articoder. Even the convention for what constitutes an agent could be defined in Articoder.

I would question whether we need `defagent` at all.

## **7. Program Processing**

The mathematical essence might be remarkably simple:

\\[ P\_{t+1}=D_t(P_t) \\]

where:

\\[ D_t\in P_t \\]

Here, membership means that the developer is a named component of the program being developed.

The transformation operator is contained within the object it transforms.

That gives us recursive self-development without requiring an infinite stack of meta-programmers.

I'd keep the minimal trusted execution and activation mechanism outside this recursion, together with any externally imposed invariants. Everything else is potentially subject to development.

There is a useful analogy:

| Lisp            | Articoder                              |
| --------------- | -------------------------------------- |
| List            | Prog                                   |
| List processing | Program processing                     |
| `cons`          | Program composition                    |
| `car` / `cdr`   | Program decomposition                  |
| `eval`          | Program execution                      |
| `map`           | Transformation of constituent programs |
| Macros          | Program transformations                |

Perhaps the next design exercise should be to identify **the equivalent of&#x20;**`cons`**,&#x20;**`car`**,&#x20;**`cdr`**, and&#x20;**`eval`**&#x20;for program spaces**.

Not to enumerate all the operations a coding harness might need, but to discover the smallest set of operations from which coding harnesses, development strategies, version control, debugging, and recursive self-improvement can naturally be constructed.

That feels much closer to designing a language than designing a framework.


The existing harness is intentional. It is the environment in which Articoder should develop itself, exposing practical deficiencies in its language through actual use.

Do not abandon the harness in favor of purely abstract language design. Instead, progressively express more of the harness in Articoder itself.

When encountering a deficiency, consider whether it reveals a missing elementary operation on programs, rather than merely a missing feature of the harness.

Prefer generalizations that simplify multiple existing programs. Demonstrate their usefulness by rewriting those programs in the extended language.

The development process, including its own orchestration, evaluation, communication and deployment strategies, should increasingly become an ordinary subject of prog.



<a id="second-architectural-review"></a>

- [ ] **Articoder — second architectural review**

I reviewed the current `main` of [dchichkov/progp](https://github.com/dchichkov/progp?utm_source=chatgpt.com), pinned to commit [`7354018`](https://github.com/dchichkov/progp/commit/7354018b034ef006652b6a82b70e892b3c37c24a?utm_source=chatgpt.com).

There have been **27 commits since the previous review** at `4444ba6`, in approximately three hours and twenty-two minutes.

## **Executive assessment**

**The project has substantially corrected its trajectory.** Several of the most important deficiencies identified in the previous review have been addressed, including ones I expected would require considerably more work.

In particular:

- There is now a general, lexically scoped `defprog` evaluator.
- Parallel development strategies are executable, model-generatable Lisp programs.
- The practical project coder runs an editable Lisp development strategy.
- That strategy has been modified, benchmarked, deployed and used for subsequent development.
- A running application can genuinely suspend at a missing skill, acquire its implementation and resume without repeating earlier effects.
- Suspended computations can, within defined limitations, survive process termination and be recovered.

The new concern is somewhat different from the previous one. **Articoder is becoming a credible program-processing language, but process processing is not yet its central abstraction.** There are now several implementations of process-related concepts—suspension, evaluation, experimentation, communication, review, deployment—but they are not yet unified into a general notion of a process.

### **Progress since the previous review**

**General checked Lisp evaluation**

Previously absent → implemented

**Higher-order programs**

Restricted → general lexical functions

**Parallel coding harnesses**

Host-only → checked Lisp

**Structural editing and merging**

Preview → callable merged revisions

**Self-developing project harness**

Toy experiment → practical strategy evolution

**Missing-skill continuation**

Call-entry replay → actual suspended execution

**Persistent process recovery**

Previously absent → restricted implementation

**A/B evaluation and learned behavior**

Additional working examples

**Unified program and process semantics**

Still fragmented

**Complete self-hosting**

Partial

**Isaac Sim / VLA / RL**

Still prospective

Source-level assessment; the repository's reported live experiments were not independently rerun.

I would now be much less concerned about the project becoming merely another coding harness. There is evidence that using the harness to develop Articoder from within is producing meaningful language improvements.

## **1. The most important changes**

The following files represent a fairly fundamental architectural shift.

| New file                                                                                                                | Contribution                                                  |
| ----------------------------------------------------------------------------------------------------------------------- | ------------------------------------------------------------- |
| [`prog_eval.hy`](https://github.com/dchichkov/progp/blob/7354018/prog_eval.hy?utm_source=chatgpt.com)                   | General checked Lisp evaluator with explicit execution frames |
| [`prog_store.hy`](https://github.com/dchichkov/progp/blob/7354018/prog_store.hy?utm_source=chatgpt.com)                 | Callable, versioned programs and deployment                   |
| [`prog_live.hy`](https://github.com/dchichkov/progp/blob/7354018/prog_live.hy?utm_source=chatgpt.com)                   | Suspension, missing-skill resolution and continuation         |
| [`prog_checkpoint.hy`](https://github.com/dchichkov/progp/blob/7354018/prog_checkpoint.hy?utm_source=chatgpt.com)       | Serialization and restoration of supported continuations      |
| [`develop.arti`](https://github.com/dchichkov/progp/blob/7354018/develop.arti?utm_source=chatgpt.com)                   | Development expressed in Articoder                            |
| [`discover.arti`](https://github.com/dchichkov/progp/blob/7354018/discover.arti?utm_source=chatgpt.com)                 | Experimental comparison of programs                           |
| [`integrate.arti`](https://github.com/dchichkov/progp/blob/7354018/integrate.arti?utm_source=chatgpt.com)               | Integration, review and activation                            |
| [`project-strategy.arti`](https://github.com/dchichkov/progp/blob/7354018/project-strategy.arti?utm_source=chatgpt.com) | The development strategy of the actual project coder          |
| [`evolve-project.arti`](https://github.com/dchichkov/progp/blob/7354018/evolve-project.arti?utm_source=chatgpt.com)     | Development of the project coder itself                       |
| [`witness.arti`](https://github.com/dchichkov/progp/blob/7354018/witness.arti?utm_source=chatgpt.com)                   | A programmable strategy for obtaining evidence of a bug       |

The emergence of these small `.arti` programs is particularly encouraging. Previously, much of the actual behavior was hidden behind host primitives. Now there are several meaningful development strategies expressed directly in the language.

## **2. What is going particularly well**

### **2.1.&#x20;**`defprog`**&#x20;is a considerable improvement over&#x20;**`defagent`

The old `defagent` compiler was one of my biggest concerns. It assumed that agents received repositories, returned repositories, and participated in a particular coding workflow.

The new [`prog_eval.hy`](https://github.com/dchichkov/progp/blob/7354018/prog_eval.hy?utm_source=chatgpt.com) is fundamentally different.

It implements lexical closures, recursive functions, higher-order application, quotation, sequential bindings, conditionals, explicit return frames, and capability-based access to the host.

A program can now return a function:

```
(defprog make [x]
  (let [f (fn [y] (+ x y))]
    f))
```

Or receive a function:

```
(defprog apply-three [f]
  (f 3))
```

Or represent an entire development strategy.

This moves Articoder toward being an actual programming language rather than a symbolic protocol for a coding harness.

The explicit execution frames are particularly valuable because they make suspension possible without relying on CPython's exception semantics.

**This was the right architectural move.**

### **2.2. The abstract&#x20;**`prog`**&#x20;has migrated into the practical language**

The current [`develop.arti`](https://github.com/dchichkov/progp/blob/7354018/develop.arti?utm_source=chatgpt.com) is:

```
(defprog develop [program judge edit fuel]
  (let [evidence (judge program)]
    (if (nil? evidence)
      program
      (if (positive? fuel)
        (develop (edit program evidence)
                 judge edit (dec fuel))
        (out-of-fuel evidence)))))
```

This is almost exactly the semantics of `abstract/prog.hy`.

There is no special assumption about what is being developed. The subject might be a function, another developer, a policy, or a stored revision.

Then the same abstraction participates in [`evolve-project.arti`](https://github.com/dchichkov/progp/blob/7354018/evolve-project.arti?utm_source=chatgpt.com):

```
(defprog evolve
  [incumbent develop discover judge edit search fresh activate]

  (let [candidate (develop incumbent judge edit 2)
        result (discover incumbent [candidate] search fresh)]
    (activate incumbent (get result 0))
    result))
```

This is precisely the migration we discussed: discover a computational pattern in `abstract/`, then express it in the practical system.

I would continue using this approach.

### **2.3. The parallel harness is now real Articoder**

Previously, the parallel search example was executable in host Hy but not expressible in the language available to the model.

Now [`search.arti`](https://github.com/dchichkov/progp/blob/7354018/search.arti?utm_source=chatgpt.com) contains:

```
(defprog search [program goal n worker judge]
  (best
    (pmap (fn [branch] (worker branch goal))
          (fork program n))
    judge))
```

This is excellent.

And it is not simply a demonstration: the project coder can receive a model-generated plan containing these operations and apply them to independent Git repositories.

There is also a conformance test exercising a 128-candidate search, and an integration test for a model-submitted two-fork project plan.

The current host uses eight worker threads, and project plans have separate limits on provider calls and development milestones. Consequently, this is not yet a demonstration of 128 simultaneous autonomous developers. But the **language expression is independent of those implementation limits**, which is what matters at this stage.

### **2.4. Integration and review are becoming compositional**

[`integrate.arti`](https://github.com/dchichkov/progp/blob/7354018/integrate.arti?utm_source=chatgpt.com):

```
(defprog integrate [base left right review activate]
  (let [candidate (merge left right)]
    (if (review (diff base candidate))
      (activate base candidate)
      base)))
```

This is another very good example.

The repository now supports:

- Structural differences between program forms.
- Guarded subtree replacements.
- Merging independent modifications.
- Two-parent revision ancestry.
- Conflict reporting.
- Review before activation.
- Independent evaluation during activation.

The [integration test](https://github.com/dchichkov/progp/blob/7354018/test_prog_merge.hy?utm_source=chatgpt.com) exercises a declined review, successful integration, conflicting edits, and persistence across reopening the store.

A conventional software-development operation has become a small program operating on other programs.

This is much closer to the original vision.

## **3. The practical harness is now developing itself**

This is probably the most consequential improvement.

The production project coder now reads [`project-strategy.arti`](https://github.com/dchichkov/progp/blob/7354018/project-strategy.arti?utm_source=chatgpt.com):

```
(defprog develop [files]
  (baseline! files)

  (let [found (recall (goal) files milestones)]
    (if found (select! found) (select!)))

  (review!
    (if (submitted-plan?)
        (execute-plan)
        (do (prove-gap!) (verified-patch!)))))
```

The project coder's development strategy is no longer entirely hardcoded in its host implementation.

It is an inspectable and replaceable form.

The experiment in [`harness_evolution.hy`](https://github.com/dchichkov/progp/blob/7354018/harness_evolution.hy?utm_source=chatgpt.com) develops this strategy, evaluates its successor on Git projects, activates the winner and uses it for another repair.

### **Actual project-developer evolution**

**Incumbent developer**

Always asks the model to select a milestone

Articoder modifies the strategy form

**Candidate developer**

Reuses a known milestone when the goal and available files match

Paired trials and independent activation gate

**Deployed developer**

The next Git repair uses the selected revision

The [recorded experiment](https://github.com/dchichkov/progp/blob/7354018/doc/developing-the-harness.md?utm_source=chatgpt.com) reports:

| Task                                    | Incumbent model calls | Successor |
| --------------------------------------- | --------------------- | --------- |
| Familiar goal and file                  | 4                     | 3         |
| Familiar goal, different initial defect | 4                     | 3         |
| Unfamiliar goal and file                | 4                     | 4         |
| Familiar goal, required file absent     | 4                     | 4         |

### **But there is an important qualification**

The experiment demonstrates **self-modification and deployment**, not yet autonomous discovery of generally better development strategies.

The model is explicitly instructed to implement an exact-goal shortcut with a known milestone. The paired strategy comparisons use deterministic fixtures, although the strategy edit and subsequent repair can use live inference.

The improvement is closer to adding procedural memory than discovering a new development algorithm.

That's entirely fine for an initial experiment. The mechanism is the interesting result.

For a stronger next experiment, I would give the developer only an objective and a collection of development traces, rather than tell it what optimization to implement.

## **4. The acceptance-witness experiment is also interesting**

The newest development policy is [`witness.arti`](https://github.com/dchichkov/progp/blob/7354018/witness.arti?utm_source=chatgpt.com):

```
(defprog witness [prior]
  (let [proof (if prior (check! prior) None)]
    (if (none? proof)
      (retry (fn [] (check! (request!))))
      proof)))
```

Essentially, the coder remembers how it previously demonstrated a bug. If the same goal recurs, it can reuse the acceptance test rather than ask the model to generate another one.

The host still verifies that the old test actually fails on the new starting revision. If it doesn't, the developer requests a fresh test.

This is a good example of **development processes acquiring reusable procedural knowledge**.

### **Repository-reported acceptance-witness experiments**

Model requests across four repairs per strategy in each experiment

**Initial experiment**

Fresh tests

**17**

Reuse tests

**12**

**Independent repeat**

Fresh tests

**16**

Reuse tests

**12**

Reduction in requests

# **27.3%**

Repairs passing checks

# **16/16**

Source: doc/acceptance-witness.md. Reported live results, not independently reproduced.

The [experimental methodology](https://github.com/dchichkov/progp/blob/7354018/doc/acceptance-witness.md?utm_source=chatgpt.com) is improving too: paired tasks, independent repeats, withheld verification, separate activation checks, and another task using the deployed policy.

I particularly like that both acceptance-test generation and patch generation now use the same checked retry policy.

[`edit-retry.arti`](https://github.com/dchichkov/progp/blob/7354018/edit-retry.arti?utm_source=chatgpt.com):

```
(defprog edit-retry []
  (let [patch (attempt!)]
    (if (none? patch)
        (attempt!)
        patch)))
```

This is exactly how abstractions should emerge through practical use.

However, the current `witness` example still concerns recurring contracts and previously available tests. It does not yet learn how to construct better tests for novel problems.

## **5. The live execution experiment is a major milestone**

I was pleasantly surprised by this part.

[`live-world.arti`](https://github.com/dchichkov/progp/blob/7354018/live-world.arti?utm_source=chatgpt.com) is now:

```
(defprog live-world [reading]
  (tick!)

  (let [clamped (mark! "clamp" (need "clamp" reading))
        adjusted (mark! "offset" (need "offset" clamped))]
    (mark! "reuse" (need "clamp" adjusted))))
```

This is almost exactly the experiment I requested in the original review.

The application:

1. Performs a nonrepeatable action.
2. Encounters a missing capability.
3. Suspends with its execution context intact.
4. Invokes the developer to implement the capability.
5. Tests and activates the implementation.
6. Continues execution.
7. Encounters another missing capability.
8. Uses an improved developer to implement that capability.

### **One application invocation**

1. **Execute&#x20;**`tick!`

   One nonrepeatable simulated effect
2. **Suspend at&#x20;**`need clamp`

   Develop, evaluate and activate clamp
3. **Resume → result 10**
4. **Suspend at&#x20;**`need offset`

   Develop and deploy a successor to the developer itself
5. **Successor develops offset**
6. **Resume → result 13**

   Subsequent clamp invocation reuses installed code
7. **Task completes → result 10**

   Original tick occurred exactly once

The implementation in [`prog_eval.hy`](https://github.com/dchichkov/progp/blob/7354018/prog_eval.hy?utm_source=chatgpt.com#L344-L388) genuinely saves the evaluator's execution state. It is no longer replaying an entire function from its entry point.

That distinction is fundamental.

The [live experiment documentation](https://github.com/dchichkov/progp/blob/7354018/doc/live-development.md?utm_source=chatgpt.com) reports that the first subscription-backed task used 12 model calls, including developer evolution, and that two subsequent tasks reused the installed skills with zero model calls.

The subsequent invocations still yield through `need` and resolve active revisions, but they no longer require synthesis.

**This is the first convincing end-to-end representation of our original just-in-time-codegen idea.**

## **6. Process recovery and experimental execution**

The new checkpoint implementation is considerably more sophisticated than the previous call-entry replay.

The [checkpoint recovery test](https://github.com/dchichkov/progp/blob/7354018/test_checkpoint_world.hy?utm_source=chatgpt.com#L33-L69) is designed to:

- Save a suspended application.
- Kill the owning process using `SIGKILL`.
- Start another interpreter.
- Restore the application.
- Compare its result and effect history with uninterrupted execution.
- Reject a second recovery of the same checkpoint.

That is a meaningful acceptance test, not merely a test that serialization returns some data.

There is also a [preview mechanism](https://github.com/dchichkov/progp/blob/7354018/live_preview.hy?utm_source=chatgpt.com) that compares two implementations using copies of the same checkpoint.

```
(defprog compare [base candidate]
  [(trial base) (trial candidate)])
```

This is particularly relevant to the original robotics motivation.

Imagine pausing a robot's task, experimenting with two alternative behaviors in simulated copies of its environment, selecting one, and continuing the original task.

The current integer-world experiment is a primitive version of that.

### **What remains limited**

The durable checkpoint currently supports a single root frame at a direct host call, with restricted serializable state. Nested closures and arbitrary caller frames are not supported by the persistence codec, even though in-memory suspension supports checked call stacks.

Recovery is also single-use. A crash after claiming the checkpoint can require operator intervention.

These limitations are explicitly documented, which is good. I would not mistake them for general durable process semantics yet.

## **7. Where I think the next architectural problem lies**

Our recent discussion about **Program Processing versus Process Processing** is particularly timely.

The repository now contains most of the ingredients of processes.

But look at where these ingredients live:

| Process concept      | Current implementation                             |
| -------------------- | -------------------------------------------------- |
| Execution            | `_Closure` and evaluator frames in `prog_eval.hy`  |
| Suspension           | `Suspension`                                       |
| Durable continuation | `prog_checkpoint.hy`                               |
| Process history      | Checkpoint records, activity journals, Git history |
| Communication        | Mailboxes and agent identities                     |
| Parallel activity    | `pmap` and worker threads                          |
| Development          | `develop.arti`                                     |
| Evaluation           | `discover.arti`, judges and trial callbacks        |
| Supervision          | Legacy checked agent interpreter                   |
| Deployment           | `Space.activate`                                   |
| Process recovery     | Specialized checkpoint driver                      |

These are increasingly powerful, but they are not yet manifestations of one abstraction.

For example, a reviewer waiting for another agent's response and an application waiting for a missing function are currently different mechanisms.

Conceptually, both are computations waiting for a result.

```
(need "clamp" reading)
```

and:

```
(await (review candidate))
```

Both should be able to suspend their enclosing computation, retain context, receive evidence, and continue.

Likewise:

```
(await (trial candidate))
```

could represent an experiment that runs for several seconds or several days.

The duration shouldn't fundamentally change the computational abstraction.

### **An opportunity to generalize&#x20;**`Need`

The current `Need` and `Suspension` implementation might already be the seed of a more general effect and process model.

Rather than inventing another large subsystem, I would investigate whether the following could share the same mechanism:

| Request                      | Possible handler                       |
| ---------------------------- | -------------------------------------- |
| `(need skill args)`          | Retrieve or develop an implementation  |
| `(request-review candidate)` | Launch a review process                |
| `(receive pattern)`          | Wait for matching mail                 |
| `(trial candidate)`          | Execute an experimental process        |
| `(model prompt)`             | Invoke an inference process            |
| `(debug execution)`          | Inspect and intervene in a computation |

This is conceptually related to **algebraic effects and effect handlers**.

A computation expresses a request. A surrounding program determines how that request is handled. The handler can supply a result, initiate another computation, or develop the missing operation.

That gives a considerably more general interpretation to what the live development prototype has already implemented.

**The next step might not be more program-processing operations. It might be discovering that many existing operations are manifestations of the same process semantics.**

## **8. Where the implementation is still fragmented**

### **8.1. There are still multiple evaluators**

The new `defprog` evaluator is excellent, but it hasn't replaced the older execution models.

The repository now effectively has:

| Execution system                  | Current role                                |
| --------------------------------- | ------------------------------------------- |
| Native Hy                         | Host infrastructure and abstract examples   |
| `programs.hy`                     | Original scalar repair language             |
| `agent_forms.hy`                  | Original restricted agent interpreter       |
| `prog_eval.hy`                    | General checked program-processing language |
| Project-specific response parsers | Model interaction protocols                 |

The new implementation solves the original expressivity problem, but partly by adding another interpreter.

That is reasonable during migration.

I would now start migrating the old `defagent` functionality into ordinary `defprog` programs and reusable capabilities.

In particular, `(mail)`, `(issues)`, `(progress)`, and supervisor behavior should not need special implementations in a separate agent compiler.

The eventual distinction between `defprog` and `defagent` should be a library convention, if it exists at all.

### **8.2. A stored program is not entirely equivalent to an ordinary function**

There is a subtle implementation distinction in the new evaluator.

The VM recognizes its internal `_Closure` type and evaluates calls using explicit return frames. A stored `Revision`, however, is a callable wrapper around such a closure.

Consequently, invoking a `Revision` as an ordinary capability can cross a host-call boundary. A suspended skill uses `revision.runner` explicitly to avoid that boundary.

See [`prog_store.hy`](https://github.com/dchichkov/progp/blob/7354018/prog_store.hy?utm_source=chatgpt.com#L43-L55) and [`prog_eval.hy`](https://github.com/dchichkov/progp/blob/7354018/prog_eval.hy?utm_source=chatgpt.com#L366-L383).

This is worth fixing conceptually, not just operationally.

If a stored program is supposed to be an elementary value, it should have the same application and continuation semantics as a directly constructed program.

Similarly, lexical functions can be passed and returned, but nested closures do not currently have a complete independent source representation suitable for versioning.

I'd make **uniform semantics of program values** a conformance target.

### **8.3. Parallel program transformation is still backend-dependent**

The new `Space` supports cheap forks of immutable revision handles.

But SQLite operations are explicitly restricted to their owner thread, while `pmap` executes workers on separate threads.

This means a parallel map of pure evaluations works, and Git-backed workers can develop independent repositories. However, parallel workers cannot freely invoke the same `Space` object's editing and committing operations.

The relevant implementations are in [`prog_store.hy`](https://github.com/dchichkov/progp/blob/7354018/prog_store.hy?utm_source=chatgpt.com#L74-L131) and [`prog_search.hy`](https://github.com/dchichkov/progp/blob/7354018/prog_search.hy?utm_source=chatgpt.com).

Again, I wouldn't prioritize optimization. A sequential implementation would be fine initially.

The important question is whether the following expression has well-defined semantics regardless of where the program is stored:

```
(pmap
  (fn [p] (develop p judge edit fuel))
  (fork program 128))
```

That should eventually be true.

### **8.4. The meaning of a revision is incomplete**

Revision identities incorporate source, signatures and ancestry.

They do not generally incorporate the identities or versions of the host capabilities used by that source.

For example:

```
(defprog develop [form judge]
  (prog form judge shift 2))
```

may have the same revision identity even if the implementation of `shift` changes.

The checkpoint codec similarly validates the shape and names of capabilities, but not their behavioral identity.

For a self-developing language, this is important. A stored program should reproduce the behavior that was evaluated, not merely reproduce its source text.

I would investigate two concepts:

- A program as a form with a versioned environment of definitions.
- A process as a running instance with a pinned program, state and capabilities.

That would also clarify what it means to deploy a new version into an existing process.

## **9. Specific correctness and architecture findings**

These are source-level findings that I'd give to Articoder as concrete problems to investigate.

| Priority | Finding                                                                                                                   |
| -------- | ------------------------------------------------------------------------------------------------------------------------- |
| High     | Stored revisions and direct checked closures do not have entirely uniform suspension semantics.                           |
| High     | Revision identity does not pin the complete executable dependency environment.                                            |
| High     | Actual project CI still requires macOS `sandbox-exec`, blocking the intended Linux/Isaac environment.                     |
| High     | The general program store accepts source through a different reader path than the checked evaluator.                      |
| Medium   | Preview promotion verifies candidate evaluation but lacks a general programmable comparison of complete process outcomes. |
| Medium   | Review execution and review acceptance remain distinct but inconsistently represented.                                    |
| Medium   | Persistent continuations cannot yet represent nested checked calls or arbitrary process state.                            |
| Medium   | Several development strategies still depend on specialized host workflows.                                                |

A few deserve explanation.

**Reader consistency.** `prog_eval.hy` has a bounded, restrictive reader that checks input before invoking the Hy reader. But [`Space.commit`](https://github.com/dchichkov/progp/blob/7354018/prog_store.hy?utm_source=chatgpt.com#L22-L26) also has its own `_read-one` path that calls `hy.read-many` directly before compilation. The checked compiler subsequently validates the resulting form, but the pre-reader restrictions are not uniformly enforced. I would consolidate the source admission paths.

**CI trust.** The sandbox is valuable for isolating candidate code, but the CI result marker is emitted from the same interpreter executing candidate code. The host trusts that marker and the process exit status. For ordinary cooperative development this may be sufficient; for independently verifying potentially adversarial generated programs, it is not a strong evidence boundary.

**Review semantics.** The practical project coder requires a review to occur when `GUIDELINES.md` is present. However, a low review score does not itself prevent publication. Meanwhile, `integrate.arti` treats review as an explicit acceptance decision. Both policies can be valid, but Articoder should make the difference expressible rather than implicit.

**Witness provenance.** The witness loader checks the reported patch against Git ancestry and contents, and reruns the recovered test. These are useful safeguards. But I did not find an explicit signature verification in `load-witness`, despite documentation describing prior signed repairs. If signature provenance is meant to be part of acceptance, that needs enforcement.

**Preview semantics.** A candidate can pass its skill evaluator yet change the overall continuation in undesirable ways. The preview records both outcomes, but promotion checks that simulation succeeded and evaluation passed; it does not itself apply a general comparator to the two complete outcomes. I'd allow an ordinary Articoder judge to determine whether the behavioral difference is desirable.

These are not reasons to abandon the architecture. Most are consequences of the abstractions becoming powerful enough that their semantics now matter.

## **10. How far has the project moved toward self-hosting?**

The repository continues to grow quite rapidly.

### **Repository size across reviews**

Tracked file contents, excluding Git history

Initial prototype

**76 KB**

First review

**564 KB**

Abstract process added

**626 KB**

Current revision

**924 KB**

But unlike during my first review, the growth is now accompanied by a substantial increase in expressive power.

| Category                    | Previous review | Current |
| --------------------------- | --------------- | ------- |
| Tracked files               | 104             | 165     |
| Implementation and examples | 314 KB          | 490 KB  |
| Tests                       | 173 KB          | 267 KB  |
| `.arti` files               | 5               | 18      |

The increase in actual Articoder programs is encouraging.

I wouldn't penalize the repository for needing a VM, checkpoint codec, storage layer, model transports and test infrastructure. These are legitimate implementation requirements.

Instead, I would distinguish complexity of **mechanism** from complexity of **strategy**.

### **What should migrate into Articoder?**

**Development strategy — increasingly mutable**

Planning, search, context selection, debugging, reviews, evaluation, learning, deployment policy

**General program and process semantics**

Application, composition, effects, continuations, identity, versioning

**Host mechanisms**

Storage, scheduling, Git objects, model transports, sandboxing, devices

The upper layer is beginning to migrate successfully.

The largest remaining area is `project_agent.hy`, now approximately 38 KB. Its editable Lisp strategy orders several major host stages, but most of the internal logic of those stages remains host code.

I would continue decomposing it, not by indiscriminately rewriting Python/Hy into `.arti`, but by identifying independently useful operations on programs and processes.

## **11. The learned-policy experiment**

[`learned_policy.hy`](https://github.com/dchichkov/progp/blob/7354018/learned_policy.hy?utm_source=chatgpt.com) introduces another promising direction.

A lookahead teacher supplies examples of how to move along an integer line. Articoder searches 25 candidate policies, evaluates them on fresh episodes, and activates a cheaper policy.

The teacher searches possible future actions. The retained policy can implement the simpler rule directly.

This is a small but relevant demonstration of **procedural consolidation**.

It is not yet neural-network distillation, reinforcement learning, or a general robot-learning system. It is essentially finite symbolic hypothesis search using teacher demonstrations.

Nevertheless, it establishes an important property of the language:

The same development and selection machinery can compare programs representing entirely different implementation strategies.

Eventually, those candidates could be Python programs, VLA-backed behaviors, PyTorch policies or optimization routines.

I'd preserve this experiment as a minimal reference.

## **12. What I would add to&#x20;**`abstract/`**&#x20;now**

Interestingly, the implementation has begun to move ahead of the abstract layer.

`abstract/prog.hy`, `abstract/process.hy` and `abstract/mail.hy` remain useful, but they don't yet express the new general continuation and experimental execution semantics.

Given our recent discussion, I would introduce an abstract experiment around `proc`.

Not a large implementation. Not another interpreter. Just enough to describe the semantics of an ongoing computation.

Perhaps:

\\[ \operatorname{step}(p,e)\rightarrow(p',o) \\]

where \\(p\\) is a process, \\(e\\) an incoming event or result, \\(p'\\) its successor state, and \\(o\\) the newly emitted observations or requests.

A process might produce one of:

```
(done value)

(failed evidence)

(await request continuation)
```

The last form is especially important. It says the computation needs something before it can proceed.

Then, abstractly, debugging, review, experimentation and synthesis could all become handlers of requests.

A hypothetical development process:

```
(defprog develop [form judge edit]
  (let [evidence (await (judge form))]
    (if (nil? evidence)
        form
        (develop
          (await (edit form evidence))
          judge
          edit))))
```

A review-enhanced development process:

```
(defprog reviewed [develop reviewer]
  (fn [form goal]
    (let [candidate (await (develop form goal))
          evidence (await (reviewer candidate))]
      (if (accepted? evidence)
          candidate
          (await (develop candidate evidence))))))
```

Here, `reviewed` is a process combinator. It receives a development strategy and a review strategy and produces a new development strategy.

A debugger could be another such combinator.

The important research question is whether **the same&#x20;**`await`**&#x20;and continuation semantics can accommodate model inference, human review, mail, experiments, development and debugging**.

These examples are proposed semantics, not syntax currently supported by the checked evaluator.

## **13. The next experiment I would prioritize**

I would move beyond the current integer-world demonstration, but still not require Isaac.

Imagine a continuously running application that has a developer, a reviewer and a debugger.

All participants are themselves developable programs and potentially long-lived processes.

The application encounters a deficiency. The developer proposes a candidate. The reviewer asks for an experiment. The experiment takes time, so the review suspends. Meanwhile, another application request arrives.

Then, while the overall development activity remains ongoing, the developer improves the review strategy.

The revised reviewer becomes active for subsequent reviews, without losing the identity and history of the original development process.

That would test several interesting properties simultaneously:

- Processes can receive other processes as subjects.
- Processes can suspend while waiting for results.
- A process can participate in the development of another ongoing process.
- An ongoing process can acquire a new implementation.
- Development methodology is expressible using process composition.

Crucially, I would try to express this **without adding new workflow-specific compiler cases**.

The existing `Need`, `Suspension`, `mail`, `prog`, `develop`, and `activate` implementations might already be enough to construct the experiment after some generalization.

## **14. Suggested priorities**

I would give the Articoder developers the following research objectives, in roughly this order.

| Priority | Objective                                                 | Acceptance experiment                                                                                               |
| -------- | --------------------------------------------------------- | ------------------------------------------------------------------------------------------------------------------- |
| P0       | Unify program application                                 | A stored revision, lexical function and directly compiled form have equivalent application semantics.               |
| P0       | Generalize suspensions into process requests              | Missing skills, model inference and waiting for mail use a shared mechanism.                                        |
| P0       | Make the development process itself a manipulable process | Compose development, review, debugging and experimental evaluation in ordinary Articoder.                           |
| P1       | Migrate legacy agents                                     | Express existing supervisors and communicating agents through general programs and process operations.              |
| P1       | Pin executable environments                               | Reproduce an evaluated program despite subsequent changes to dependencies.                                          |
| P1       | Improve self-development evidence                         | Let Articoder discover its own harness modifications from broad benchmarks, rather than prescribe the optimization. |
| P1       | Unify program-space backends                              | The same development expressions work on stored forms and Git-backed programs.                                      |
| P2       | Introduce a richer stateful world                         | Demonstrate speculative development and ongoing adaptation in a simulator.                                          |
| P2       | Introduce learned implementations                         | Generalize the symbolic distillation example to actual model or policy training.                                    |

I would not prioritize inference costs, parallel scaling or latency optimization just yet. As you said earlier, those are optimizations. The semantics should come first.

## **15. Overall assessment**

My updated subjective assessment:

| Dimension                           | Previous assessment | Now  |
| ----------------------------------- | ------------------- | ---- |
| Abstract kernel                     | 9/10                | 9/10 |
| Revision and deployment foundations | 8/10                | 9/10 |
| Experimental methodology            | 7/10                | 8/10 |
| Coherence of language semantics     | 4/10                | 7/10 |
| Alignment with original motivation  | 5/10                | 8/10 |
| Continuous self-programming         | 3/10                | 7/10 |
| General process processing          | —                   | 4/10 |

These scores assess the research direction and prototype architecture, not production readiness.

The most significant change is that there is now a practical connection between:

```
(prog form judge edit fuel)
```

and a running Git development harness which can change its own strategy while participating in the execution of a larger application.

That is a substantial achievement.

### **Verification limitations**

I inspected the latest repository tree, commit history, new interpreters, revision store, practical harness, checkpoint mechanisms, experiment implementations and selected acceptance tests through the GitHub connector.

I could not execute the tests independently: the execution environment still lacks Hy, direct GitHub cloning fails because of network/DNS restrictions, and GitHub reports no Actions runs. Live experiment results above are attributed to the repository's documentation. I focused on `main` and did not exhaustively review every experimental branch. No repository modifications were made.

## **Feedback I would give Articoder itself**

The latest changes are a substantial improvement. Continue developing Articoder from within Articoder.

The general checked evaluator, callable revisions, higher-order development programs, structural integration, self-deploying project strategy, and live continuation experiments are particularly promising.

The next question is whether Program Processing should generalize into Process Processing.

An ongoing development activity is not merely a program form. It has identity, state, history, interactions, observations, participants and continuations. Its implementation may change without terminating the activity.

Investigate whether missing-function resolution, model inference, debugging, review, communication, experimental evaluation and deployment can be expressed using a common set of process operations.

The existing Need and Suspension mechanisms may provide the foundation. Avoid introducing another collection of specialized workflows. Instead, discover general semantics that make several existing implementations simpler.

Preserve the abstract prog, judge, edit, fuel, and process examples. Extend the abstract experiments to clarify process composition, waiting, continuation and development of ongoing processes.

Continue migrating the practical development harness into ordinary, inspectable, transformable Articoder forms. Gradually unify the legacy agent evaluator and the new program evaluator.

The goal is not merely to produce programs that develop programs. It is to express processes that participate in, observe, and develop other processes — including themselves — while those processes remain alive.

Non mare coquimus; saxa liquefacimus.

I think the new terminology is increasingly justified.

`prog`**&#x20;develops forms.&#x20;**`proc`**&#x20;could develop ongoing computation.**

The repository has now implemented enough of the former that we can meaningfully investigate the latter, rather than just speculate about it.


<a id="process-budgets"></a>

- [ ] **a budget should be a first-class property of a process, rather than of a program**. The same program can be executed with different resources, and an ongoing process can decide how to distribute its resources among the processes it creates.

I would start with a multidimensional budget, without attempting to convert everything into dollars or some universal unit of computation.

**Checked planner proof.** A submitted `defprog` can run `(with-budget 100000 25 (fn [] (worker repo target)))` using the host's existing allocation scope. Run `hy -m unittest -v test_native_checked_plan_budget`: the recorded provider receives the real planner menu and submits a plan whose coder repairs a Git fixture and passes acceptance and regression checks. The test observes the worker's child token allowance, checks both a shortened deadline and an inherited deadline, and verifies that the legacy `with-tokens` fallback runs only on reservation denial.

## **1. Elementary resource dimensions**

| Resource       | Unit           | Meaning                               |
| -------------- | -------------- | ------------------------------------- |
| `tokens`       | Tokens         | Aggregate LLM inference consumption   |
| `wall-seconds` | Seconds        | Elapsed time available to the process |
| `cpu-seconds`  | Core-seconds   | Aggregate CPU execution time          |
| `gpu-seconds`  | Device-seconds | Aggregate GPU allocation time         |
| `memory`       | Bytes          | Maximum concurrent RAM usage          |
| `gpu-memory`   | Bytes          | Maximum concurrent VRAM usage         |

Tokens could optionally be subdivided into input, cached input, output and reasoning tokens, where reported. GPU consumption could be accounted for separately by device type.

But I'd keep the initial abstraction simple and extensible.

```
(budget
  :tokens       1000000
  :wall-seconds 600
  :cpu-seconds  10000
  :gpu-seconds  100000)
```

There should be no implied exchange rate between these resources. A process might have effectively unlimited GPU compute but only ten seconds to produce a result.

Also, for externally hosted models, GPU consumption will generally be unknown. We should record that as unknown, rather than inventing a conversion from tokens.

## **2. Budgets are inherited by subprocesses**

This is particularly important for Articoder.

Consider:

```
(with-budget
  (budget :tokens 1000000 :wall-seconds 600)

  (pmap
    (fn [p] (develop p judge edit))
    (fork program 128)))
```

All 128 development processes should draw from the same enclosing budget unless the parent explicitly partitions it.

They should not each receive one million tokens.

**Parent development process**

# **1,000,000 tokens**

600-second deadline

Development

**600,000**

tokens

Evaluation

**300,000**

tokens

Review

**100,000**

tokens

Illustrative allocation. Alternatively, all three processes could compete for a shared budget.

A subprocess can receive a smaller budget, but it cannot enlarge the budget granted by its parent.

Unused allocations can be returned.

This also applies recursively to agents developing other agents, including agents modifying their own development strategies.

## **3. Wall time is fundamentally different**

Tokens, CPU-seconds and GPU-seconds are additive across subprocesses. Wall time is not.

If eight processes each occupy one GPU for ten seconds concurrently, they consume:

| Resource     | Consumption |
| ------------ | ----------- |
| Wall-seconds | 10          |
| GPU-seconds  | 80          |

Consequently, I would represent wall time internally as an inherited deadline.

A process suspended while waiting for review consumes no CPU execution time while idle, but its wall-time deadline continues approaching. Its GPU allocation might or might not remain occupied.

This distinction becomes important once review, debugging, experimentation and development are potentially long-lived processes.

## **4. Budget allocation is itself a program**

This is where things become interesting.

We should not hardcode how a coding harness distributes its compute. That strategy should itself be subject to development.

```
(defprog develop [form judge edit]
  (let [candidates
        (with-budget
          (fraction (remaining) 0.7)
          (pmap edit (fork form 32)))]

    (best candidates judge)))
```

Another developer might allocate resources progressively:

```
(defprog search [form judge edit]
  (let [population (fork form 128)]
    (-> population
        (develop-with-small-budget edit)
        (select-best 16 judge)
        (develop-with-larger-budget edit)
        (best judge))))
```

Successive halving, evolutionary search, adaptive compute allocation, RL training, speculative debugging — all of these are different programs governing the allocation of resources.

The allocation strategy can itself be developed:

```
(prog allocation-strategy
      development-benchmark
      edit
      fuel)
```

**Learning how to spend compute effectively becomes another instance of program processing.**

## **5. Budget exhaustion is a process event**

I wouldn't necessarily terminate a process when it exhausts its budget.

It might instead suspend and report:

```
(exhausted
  :resource tokens
  :consumed 1000000
  :pending continuation
  :evidence partial-results)
```

The enclosing process could then decide to:

- Accept the best available result.
- Allocate additional resources, if authorized.
- Suspend development until more resources become available.
- Replace the development strategy.
- Delegate the remaining work to another process.

This fits naturally with the existing `Need` and `Suspension` mechanisms.

A process could even explicitly request additional resources:

```
(need :budget
  (budget :tokens 50000)
  "Two promising candidates remain unevaluated.")
```

The authority to grant that request belongs to an enclosing process or the runtime, not to the process making the request.

## **6. Budget, usage and fuel are distinct**

I'd preserve the existing `fuel` nomenclature in `abstract/prog.hy`, but distinguish three concepts.

| Concept  | Meaning                                         |
| -------- | ----------------------------------------------- |
| `fuel`   | Logical steps allowed in a particular algorithm |
| `budget` | Resources authorized for a process              |
| `usage`  | Resources actually consumed                     |

For example:

```
(with-budget (budget :tokens 100000 :wall-seconds 60)
  (prog form judge edit 10))
```

Here the algorithm may perform at most ten edits, independently of its token and time allowances.

The current `prog_eval.hy` also has instruction-level fuel, which serves a different purpose: bounding evaluator execution. I'd retain that as a runtime safeguard.

## **7. Resource consumption as an observation**

Every process should make its consumption inspectable.

```
(usage process)
(budget process)
(remaining process)
```

Ideally, usage can be attributed hierarchically:

```
(usage process :by-subprocess)
(usage process :by-revision)
(usage process :by-operation)
```

This would make it possible for a developer to discover that its reviewer consumes more tokens than its editor, or that an experimental strategy spends most of its GPU time evaluating unpromising candidates.

This information is valuable not merely for accounting, but as evidence for subsequent development.

## **8. The minimal abstraction**

I would aim for something close to:

```
(run form args
  :budget (budget :tokens 1000000
                  :wall-seconds 600
                  :cpu-seconds 10000
                  :gpu-seconds 1000))
```

With elementary operations:

| Operation     | Semantics                          |
| ------------- | ---------------------------------- |
| `budget`      | Describe resource limits           |
| `with-budget` | Establish a resource scope         |
| `usage`       | Observe consumption                |
| `remaining`   | Inspect remaining resources        |
| `allocate`    | Reserve resources for a subprocess |

The runtime enforces the limits, accounts for descendant consumption, and reserves resources for concurrent operations before admitting them. Exact enforcement depends on the execution backend; remote resource consumption may only be available retrospectively.

These are proposed semantics, not existing Articoder APIs.

There is a deeper reason I think this belongs in the language.

Traditional programs implicitly assume that computational resources are available until they terminate. **An agentic process must reason about its own computation as a resource-consuming activity.**

And since Articoder processes can transform their own development strategies, they should also be able to transform the strategies by which they allocate their computational resources.

I would therefore make **resource-bounded computation** one of the foundational properties of `proc`, alongside identity, state, history, communication and continuation.