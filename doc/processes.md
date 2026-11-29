# Developing a reviewer while it is running

This is the complete checked review combinator.

```lisp
(defprog reviewed [candidate reviewer decide]
  (decide candidate (reviewer candidate)))
```

Run `hy review_world.hy` from the repository root. It starts two applications with the same trial score. The first pins a reviewer that accepts scores of 10 or more and suspends at `(trial candidate)`. While that request waits, `develop` edits the threshold and `discover` measures the resulting program on fresh cases. An independent suite admits the successor through the program store's expected-revision check. The second application uses the new threshold of 5 and accepts 8. The first resumes on its original revision and rejects 8. The trace contains both request IDs, their opening effects and the deployment history. It also exercises a rejected candidate, a tie and a stale deployment. [Review program](../reviewed.arti) · [Executable experiment](../review_world.hy)

For a Git-backed trial, run `hy project_review_trial.hy OUT` with a fresh output directory. While the first review waits, the project coder repairs a small integer program using recorded fixture responses. It publishes a candidate branch, then an independent checkout tests that commit. Both reviewers receive the score from the published patch. The fixture replays against the same base and a changed goal produces a replay miss. The receipt in `OUT/receipt.json` links the commit, patch digest, reviewer revisions, decision order and child token charge. Fixture responses have estimated usage. [Git trial](../project_review_trial.hy)

A real project can also suspend its publication decision. The operator binds `project_agent.review_policy` to a checked program and passes `:on-request` to `experiment`. The handler receives the pending request after CI, can run another checked program, and resumes the first with its answer. The harness publishes only when the configured policy returns true for the exact patch and review. Existing strategies keep calling `(review! patch)`. With no explicit handler, `:skills` supplies the existing skill resolver. [Checked review wrapper](../project-review.arti) · [Passing and declining Git trials](../test_waiting_project_policy.hy)

## Advance one request

A checked program can yield anywhere it calls a bound capability that returns `Need`. Here the host binds `ask` to `Need`. A reply supplies the value of that call and the evaluator continues in the same lexical frame.

```clojure
(import proc)
(import prog_eval [Need compile-prog read-prog])

(setv program (compile-prog (read-prog "(defprog ask-score [x] (ask \"score\" x))")
                            {"ask" Need})
      p (proc.launch program [7])
      request (get (proc.observe p) "request"))
(proc.reply! p (get request "id") 8)
(proc.result p)  ; 8
```

`observe` returns detached evidence. `result` returns the actual completed value, which may itself be a program or another process. A request ID identifies one wait. A stale ID leaves the current wait available. Use `(proc.cancel! p request-id)` to discard the current continuation without running it. A checked supervisor can call `proc.cancel!` as a bound capability. The process then reports `cancelled`, and a late reply is rejected. A trusted handler can supply a value or run a checked program on the saved stack. Use `(proc.launch program args :services bindings)` to pin a mapping of service names to stored revisions, then `(proc.serve! p request-id revision-id)` to dispatch to the admitted binding. These processes run in memory on the evaluator's owner thread. Durable recovery currently has a smaller supported subset. [Process API](../proc.hy) · [Checkpoint format and recovery](live-development.md)

## Await a child process

Bind `proc.await-result` in a checked parent program to return a finished child's value or forward a waiting child's requests. Each forwarded request gets a fresh parent ID. Only one parent can forward a given child: a competing await fails without publishing a request. The child's own ID remains visible in `observe`, but `handle!`, `serve!`, `reply!`, and `fail!` reject direct use of that ID while the parent owns the wait. For nested awaits, answer through the outermost parent.

Failing the owning parent retires its forwarded ID and releases, rather than fails, its immediate child. That child is still waiting under its original ID and can be handled directly or awaited by another parent. If the released child itself forwards a request, it still owns that next wait.

## Retry a failed worker

Launch `(proc.retry-supervisor)` with `[worker args limit]`, where `worker` is a pinned checked worker and `limit` is an integer counting all launches, including the first. Each retry starts a fresh child with the same worker and arguments. Read the report with `proc.result`: `attempts` contains the terminal child observations in launch order, and `done` includes the original worker value under `result`. If all attempts fail, the report is `exhausted`; a zero limit exhausts without launching a child.

If a child waits, the supervisor returns a `waiting` report with the live process under `child`. The caller can handle that child's existing request directly. The supervisor does not forward the request, replay the child, or schedule more retries after handing it back.

## Repair a failed step in place

Bind `(repairable "repair-score" step ZeroDivisionError)` from `prog_live` as a
capability in a checked program. On the selected failure, `observe` shows a
waiting request with the original arguments and a `failure` diagnostic. A
`proc.handle!` handler can pass that wait to `resolve-need` so an authorized
evaluator checks the replacement before it runs on the saved stack.

Wrap a synchronous step that is safe to retry. Keep effects that must occur
once outside that step. The caller, the enclosing skill's locals, and the
remaining evaluator fuel carry through this boundary. The repair request
lives in memory. [Adapter](../prog_live.hy) · [Acceptance test](../test_repairable_step.hy)

## Account for a process

The process captures its active allowance at launch and uses it when a later reply resumes it. Its observation carries the shared budget and its own model usage by operation. Two processes may therefore see the same remaining balance and different usage. The host can reserve a smaller child allowance with Hy's `(with [child (allocate tokens)] ...)`; the child inherits the absolute deadline. Unused tokens return on exit, and missing provider usage keeps the estimate charged. Evaluator fuel counts checked instructions separately. [Budget implementation](../run_budget.hy) · [Project command options](project-coder.md#project-coder-context)
