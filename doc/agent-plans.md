# Compose agents in Lisp

**A coder can call itself.** A leaf goal supplies a contract and test cases. A list asks the same coder to repair each part on the same revision history. The outer loop checks the whole list again, since fixing one part can break another.

```lisp
(defagent coder [repo goal]
  (until (satisfies? repo goal)
    (if (list? goal)
      (for [part goal] (coder repo part))
      (revise! repo goal (diagnose repo)))
    (test! repo))
  repo)
```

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

Desktop runs the submitted form as a coding job. `(code-status)` gives its review branch and report. The project CLI accepts the same form through `--plan`. The report identifies the submitted definition, worker revisions, child reports, and returned checkout. The host reruns each declared acceptance module and the baseline tests on the returned revision before publishing. Nested execution shares an allowance of 32 provider calls, eight forks, eight milestones and 4,096 evaluation steps.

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
