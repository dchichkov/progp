# Compose agents in Lisp

**A list of goals shares a revision.** A leaf goal supplies a contract and test cases. A list asks the same coder to repair each part on the same revision history. The outer loop checks the whole list again, since fixing one part can break another.

```lisp
(defagent coder [repo goal]
  (until (satisfies? repo goal)
    (revise! repo goal (diagnose repo))
    (test! repo))
  repo)
```

For expression repairs, the model sees the last valid expression in its prompt. A coder can also request the exact text of its last proposal with `(context (diagnose repo) (previous-attempt-source repo))`. This lets it inspect malformed Lisp alongside the diagnostic. A fresh fork starts with empty attempt evidence. Edits to work documents leave that evidence intact.

A model can emit a static plan using the same forms. Here `lower` and `upper` are goals that test the two bounds of a clamp function. Saving the definition preserves the call and its arguments for inspection, editing and benchmarking.

```lisp
(defagent bounds [repo lower upper]
  (coder repo [lower upper])
  repo)
```

**A supervisor takes agents as arguments.** In `board-fix.arti`, the implementer handles authorized publishing and readback. The reviewer repairs the access checks. The supervisor rechecks both goals on the same revision, so a reviewer who disables every post sends the work back to the implementer.

```lisp
(defagent board-fix [repo implementer reviewer publish access]
  (until (satisfies? repo [publish access])
    (implementer repo publish)
    (reviewer repo access))
  repo)
```

Bind each role with `(load-agent store revision-id)`. The same saved supervisor can exercise a different pair of workers by changing those two arguments.

**A coder can prepare a repository for another coder.** This is the complete plan in `fork-experiment.arti`.

```lisp
(defagent experiment [repo converter setup goal]
  (let [work (converter (fork repo) setup)]
    ((agent-at work 'coder) work goal)))
```

`fork` creates an independent local Git repository at the supplied commit. The converter prepares it, including its own `coder.arti`. The final call loads that definition from the converted revision, runs it on `goal`, and returns the resulting repository. Its `experiment` branch carries the conversion and trial commits with their original ancestry.

In Hy, `(project-repository root ref output invoke)` from `plan_project` binds the source and the directory for forks and CI reports. Supply `setup` and `goal` as `(project-goal contract check)` values. Each check receives a pinned revision. Project edits use the existing project coder and its CI runner. After the call, `(get result :snapshot :root)` gives the checkout path and `(get result :snapshot :commit)` gives the exact commit. Run `hy test_delegation.hy -v` for both offline scenarios.

## What the model can emit

Writable Desktop chat and the project coder's planning turn receive the same `(project-plans …)` menu. Either model can return this bare Lisp reply. The host binds `repo` to an isolated checkout and binds each remaining parameter in order.

```lisp
(run-plan
  (defagent experiment [repo converter setup trial]
    (let [work (converter (fork repo) setup)]
      ((agent-at work 'coder) work trial)))
  coder
  (goal "Install a standalone coder." "test_conversion")
  (goal "Make value.hy return two." "test_trial"))
```

A worker argument can be the bundled `coder` or an inline `defagent`. Each goal names a new top-level acceptance module. On an edit turn, `(create "coder.arti" (defagent …))` writes a checked agent definition directly. The next `agent-at` loads it from the committed fork.

Desktop runs the submitted form as a coding job. `(code-status)` gives its review branch and report. The project CLI accepts the same form through `--plan`. The report identifies the submitted definition, worker revisions, child reports, and returned checkout. The host reruns each declared acceptance module and the baseline tests on the returned revision before publishing. Nested execution shares an allowance of 32 provider calls, eight milestones and 4,096 plan steps. A legacy plan has eight Git forks. A top-level `defprog` plan can use its working fork plus 128 experiment forks. `pmap` runs at most eight workers at once.

**Fill one step in a supervisor's plan.** A coder can supply the worker call as a Lisp expression. The planner expands the definition, checks it, and records the resulting plan before dispatch. Exactly one unquoted hole must match the name.

```lisp
(run-plan
  (fill-hole (defprog attempt [repo worker goal] (hole "repair"))
             "repair" (worker (fork repo) goal))
  coder (goal "Make value.hy return two." "test_value"))
```

**Break ties between passing repairs by counting changed paths.** This checked plan rejects failing candidates, prefers the passing repair that changes fewer paths, and keeps the first on an exact tie.

```lisp
(run-plan
  (defprog smallest-repair [repo worker goal]
    (let [score (fn [p] (if (satisfies? p goal) 1 None))
          cost (fn [p] (len (changed-files repo p)))]
      (best (pmap (fn [p] (worker p goal)) (fork repo 2))
            (tie-break score cost))))
  coder
  (goal "Make value.hy return two." "test_value"))
```

`changed-files` compares the two pinned Git trees. The same score function works with the existing four-argument researcher. For revision IDs, supply score and cost functions that look up each ID, bind `rank` to `(tie-break score cost)`, and call `(discover incumbent candidates rank rank)` to use that ordering in both trials.

**Give a checked worker a token and time allowance.** In a submitted `defprog`, `(with-budget 100000 25 (fn [] (worker repo goal)))` reserves 100,000 tokens and runs the worker with the earlier of the parent deadline and 25 seconds from scope entry. Pass `None` for seconds to inherit the deadline. The scope returns the worker's result and refunds unused tokens. Use `(with-tokens n thunk fallback)` when you want a fallback in the parent scope: it runs only if the token reservation is denied, not if the admitted worker fails.

**Use the same development loop on Git forks and stored revisions.** `develop` accepts only when its judge returns `None`. Every other result, including `False`, is evidence passed to the editor along with the candidate. Fuel counts edits, not judgments: a rejected candidate with no edits left raises `Edit budget exhausted`.

```lisp
(defprog choose [repo worker goal]
  (let [ready? (fn [p] (satisfies? p goal))
        repair (fn [p] (develop p (fn [v] (if (ready? v) None goal)) worker 1))]
    (best (pmap repair (fork repo 2)) (fn [p] (if (ready? p) 1 None)))))
```

Use `choose` as the definition in `run-plan`, with a checked worker and a goal. For SQLite, compile the same form with the bindings from `Space.operations()` plus `best` and a `satisfies?` predicate, and pass a worker that edits stored revisions. The loop is shared; the editing and checks remain backend-specific. Git workers can run concurrently and the host still reruns acceptance and regression checks before publishing. SQLite edits run in input order on the connection's owner thread.

## Inspect the work

A coder can bind a work value, pass it to another agent, or use it as repair evidence. This definition asks for the first three backlog entries and the guidelines at the revision it is working on.

```lisp
(defagent repair [repo goal]
  (let [backlog (todo 1 3)]
    (unless (satisfies? repo goal)
      (revise! repo goal (context backlog (guidelines)))))
  repo)
```

| Form | Value |
| --- | --- |
| `(todo)` | Top-level list entries in the pinned backlog, such as `(item open "Review delivery")` and `(item done "Add mailbox")`. Prose can appear as a `note`. An absent backlog gives `(todo)`. |
| `(guidelines)` | The pinned project guidelines as text, or `(guidelines None)` when absent. |
| `(plan)` | The executing agent definition inside a checked agent. In a project run, the submitted `run-plan` or the selected `milestone`. Before selection, `(plan None)`. |
| `(step)` | The current Lisp expression inside a checked agent, or the project stage, such as `"edit"`. Desktop shows the final status when the run ends. |
| `(goal)` | The bound goal, usable as a worker argument. Inspection and repair evidence show its public contract. A project run exposes its stated objective. |
| `(progress)` | Actor, public goal, status, and step, followed by the same fields for delegated project runs. Unknown fields are `None`. |
| `(budget)` | Limits in scope. These can include remaining repairs and provider calls, shared plan counters, and the project’s context and confirmation thresholds in tokens. |
| `(cost)` | Recorded calls, input tokens, output tokens and estimated USD for the repository or project run. Project totals include reported child runs. Unknown measurements and subscription dollar estimates are `None`. |

`TODO.md` and `GUIDELINES.md` remain the versioned sources. A coder can request a slice with `(todo start count)` by entry or `(guidelines start count)` by line. Both start at one and accept up to 80 entries or lines per slice.

On a project model turn, return a bare query or group several in one reply, such as `(inspect (todo) (step) (budget))`. The next model call receives their Lisp values. This inspection leaves the source excerpt allowance available. In Desktop, use `(eval (todo))` or `(eval (list (goal) (budget) (cost)))`. Desktop uses the latest run in that chat and its pinned base. Before the first run, project documents come from HEAD.

### Edit a work list

A checked agent can change the backlog and guidelines on its project fork. Each change creates a Git revision signed by the acting agent. A fresh read on that fork sees the change immediately.

```lisp
(defagent close-first [repo goal]
  (let [entry (first (todo))]
    (setf (nth 0 (todo)) (subst 'done 'open entry)))
  repo)
```

`list`, `cons`, `append`, `first`, `rest`, `nth`, `subseq`, and `subst` produce values a coder can bind and pass on. For these operations, a TODO is a sequence of entries and guidelines are a sequence of text lines. Lisp indices start at zero and a slice excludes its end. The paged readers `(todo 1 3)` and `(guidelines 1 3)` keep their one-based start and count.

| Form | Effect |
| --- | --- |
| `(push entry (todo))` | Prepend the entry and return the updated list. |
| `(pop (todo))` | Remove and return the first entry, or return `None` when empty. |
| `(setf (nth 0 (todo)) entry)` | Replace one existing entry. |
| `(setf (subseq (guidelines) 1 1) (list "Run CI."))` | Insert a line at index one. An empty replacement deletes the selected range. |
| `(setf (todo) entries)` | Assign the complete list. |

In a project coding turn, the planner can select `[(todo)]` or `[(guidelines)]` in its milestone, and the editor can return `(edits (push '(item open "Review mail") (todo)))`. The normal acceptance tests and CI run on the proposed change. In Desktop, `(eval (first (todo)))` previews an entry. Writable chat exposes editing through the project coder and submitted plans.

A run owns its current goal, plan, and step. Budget and cost come from the runtime’s limits and receipts. List operations can build new values from their Lisp representations. The writable document places are `(todo)` and `(guidelines)`.

### Supervising a worker

The [readiness example](../supervised-fix.arti) assigns one worker to one issue on a fresh project fork. The same worker runs twice. On the first call it asks for a fixture. On the second it uses the supervisor's decision as evidence for the repair.

```lisp
(if (empty? (mail '(resolved _)))
  (send! (supervisor) '(blocked "Verify readiness" "Which fixture should I use?"))
  (revise! repo goal (mail '(resolved _))))
```

- **Inspect progress.** A checked coder reads `(progress)`. From Desktop, `(eval (progress))` shows the latest run in that chat. The parent report updates as the child moves through editing and CI. A child entry contains its actor, goal contract, status, and step. Private repair evidence stays in the child's mailbox and run records.
- **Escalate a blocker.** `(supervisor)` identifies the immediate checked caller. Addressing a private `(blocked "title" "reason")` to it creates an entry in that caller's `(issues)` list, shaped as `(issue id sender title reason)`. The outermost agent has no caller. Agents can still publish shared work through existing board topics.
- **Record and close a follow-up.** The supervisor copies the title into `(todo)` on its fork and calls `(resolve! id "decision")`. The worker receives a private reply threaded to the original message. An identical retry reuses the reply. The supervisor marks the TODO done only after `(satisfies? repo goal)` passes. The plan uses a fresh worker address, one outstanding decision, and a newly prepended TODO. The pattern in `(mail 'pattern)` filters the actor's eight most recent deliveries. `(issues)` also includes older unresolved blockers.

To reproduce the example, start with a committed Git project containing `value.hy` with `(defn ready [] False)` and one passing top-level unittest module. For example, save this as `test_base.hy` in that project.

```hy
(import unittest)
(import value [ready])

(defclass Base [unittest.TestCase]
  (defn test-boolean [self] (.assertIsInstance self (ready) bool)))
```

From the Articoder checkout, run the plan on that project using the signed-in subscription. Choose a new output directory and an unused review branch for each run.

```sh
hy project_agent.hy --subscription --root /path/to/fixture \
  --plan "$(cat supervised-fix.arti)" --out /path/to/new-run --branch review/readiness
```

The review branch contains the passing acceptance test, the change to `value.hy`, and the completed TODO. The parent report records the worker identity, child stages, final status, and returned revision.
