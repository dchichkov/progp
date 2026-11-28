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
