# A minimal `prog`

Lisp’s `eval` asks what value a form has in an environment. Here the question is *what form would satisfy this goal?* The useful idea to borrow is that a program has a representation on which another program can operate. [McCarthy, *Recursive Functions of Symbolic Expressions*](https://www-formal.stanford.edu/jmc/recursive/node3.html)

`(prog form judge edit fuel)` returns the first form the judge accepts. The judge is an executable goal. It returns `None` for success or evidence the editor can use. An edit consumes one unit of fuel.

```hy
(let [why (judge form)]
  (cond
    (is why None) form
    (= fuel 0)    (raise (Unsolved form why))
    True          (prog (edit form why) judge edit (- fuel 1))))
```

[prog.hy](prog.hy) runs this recurrence as a loop. Even with zero edits left, the judge sees the last form. In the practical coder, the example evaluator produces failing cases and the repair step uses them to propose a successor. At the next level, a coder definition can occupy the `form` slot and a benchmark can occupy the `judge` slot.

## A writer edits itself

Start with `(fn [x] (+ x 0))` and ask for a function that returns 5 at 3. The first writer is itself a form.

```hy
(fn [form gap] (shift form (min gap 1)))
```

Each example form contains one integer literal. `shift` adds the given amount to that literal. The target needs an increase of two. The writer makes an edit of one, leaving a gap of one.

Now ask the writer to **repair the target in one edit**. In the following call, `writer` is the source being edited and `(hy.eval writer)` supplies the function doing the editing.

```hy
(prog writer one-edit-goal (hy.eval writer) 1)
```

The writer applies the remaining gap to its own source, changing `(min gap 1)` to `(min gap 2)`. The judge runs the revised writer on the original target to verify it. That writer produces `(fn [x] (+ x 2))`. The ability to shift a literal was supplied up front. The size of the edit came from running the program.

## A writer deploys its successor

[process.hy](process.hy) keeps an append-only history of forms in one event loop. `(active history)` gives the revision index and its form. `(develop! history judge edit fuel)` pins that revision and runs `prog`. `deploy!` appends the accepted form if the pinned revision is still active. The new form becomes active and earlier revisions stay in the history.

`all-judges` returns the first non-`None` evidence, including `0`. The writer example composes the one-edit goal as CI, a review of the writer's source, and an A/B judge that prefers a smaller remaining gap on a second task. `ab-judge` runs the baseline trial once and uses the supplied preference to compare each candidate. The writer edits and deploys its own form. The next development call takes its editor from that active revision and repairs the target in one edit.

`advance!` runs the active development form on itself and deploys the successor when an independent guard accepts it. The example increases its own fuel from one edit to two, then uses the new active form to solve a goal that takes two edits.

## One process runs while another waits

From this directory, with Hy installed, run:

```sh
python -B -m hy process.hy
```

After the development demo, the script prints:

```text
first waiting ('score', 4)
second done 18
first done 8
third failed score declined
```

In `(waiting request continuation)`, the continuation is a function saved for later, not shown in the trace. The host calls the second process's continuation before touching the first's. A reply produces `(done value)`; in this example, `None` declines the request and produces `(failed evidence)`. No scheduler or practical VM is needed.

### A repair waits for judgment

`prog-waiting` uses `then-state` for both callbacks: a completed judge supplies `None` for acceptance or evidence for the editor, and a completed edit supplies the next candidate. A failed callback passes through unchanged. A waiting callback keeps its request and wraps its actual continuation, so a reply advances the repair without calling that callback again.

Run this in Hy from `abstract/`:

```hy
(import hy)
(import prog [prog-waiting])
(import self_edit [seed shift gap-at-three])

(setv edits [])
(defn edit-now [form gap] #("done" (shift form gap)))
(defn edit [form gap]
  (.append edits gap)
  (edit-now form gap))
(defn judge [form]
  (if (= form seed)
      #("done" (gap-at-three form))
      #("waiting" #("judgment" form)
        (fn [score] #("done" (or (- 5 score) None))))))
(defn judge-now [form] #("done" (gap-at-three form)))

(setv [status [_ candidate] reply] (prog-waiting seed judge edit 1))
(print "first" status)
(setv [status other] (prog-waiting (shift seed 1) judge-now edit-now 1))
(print "second" status (hy.repr other))
(setv [status repaired] (reply ((hy.eval candidate) 3)))
(print "first" status (hy.repr repaired) "edits:" (len edits))
```

The first repair waits on `(fn [x] (+ x 2))`. The second repair finishes before the host supplies the first candidate's score of `5`. The first then returns that same form with one edit recorded. The host is responsible for replying once to each request; these in-memory closures cannot survive a restart.

## A goal arrives by mail

A selection pairs a mailbox with a Lisp pattern. When a message arrives, the subscription replays that selection from its cursor into the recipient’s context. The judge can take its goal from that context.

```hy
(import hy)
(import mail [mailbox where subscribe! send!])
(import prog [prog])
(import self_edit [seed shift])

(setv board (mailbox '(topic "patches@progp.test" goals))
      goals (where board '(goal (at _ _))))
(with [turn (subscribe! goals)]
  (send! board "dev@progp.test" '(update "Build is green"))
  (send! board "dev@progp.test" '(goal (at 3 5)))
  (setv [notice] (get turn :notices)
        [_ [_ x target]] (get notice -1))
  (defn judge [form] (or (- target ((hy.eval form) x)) None))
  (prog seed judge shift 1))  ; (fn [x] (+ x 2))
```

`_` matches one form. The update never enters the turn. Leaving `with` disconnects the listener. Pass its saved cursor to `subscribe!` to catch up, or use `(read-since goals cursor)` for one batch. A private reply uses a mailbox shared by the two participants and can cite the ID returned by `send!`.

[mail.hy](mail.hy) models one in-memory event loop. The host supplies the sender, creates one mailbox per address and gives it to its participants. The [project harness](../doc/communication.md#topics-direct-messages-and-notifications) uses SQLite to deliver a matching notice to a reviewer’s next model turn.

### Review and revise with named holes

Keep the subscription filter `(review-request (revision _))`. Once a notice arrives, `match-template` can name the subtree that `_` admitted. The same operation can take apart the writer from the one-edit example:

```hy
(import mail [match-template fill-template])
(import self_edit [writer])

(match-template '(review-request (revision (? rev)))
                '(review-request (revision "a")))  ; {'rev '"a"}
(setv template '(fn (? args) (shift form (? step)))
      parts (match-template template writer)
      (get parts 'step) '(min gap 2))
(fill-template template parts)  ; (fn [form gap] (shift form (min gap 2)))
```

A mismatch returns `None`; a match without names returns `{}`. Repeated names must capture equal forms. Filling requires a value for each name and inserts it without interpreting it. In a `where` filter, `(? rev)` still means that literal expression, not a capture.

The project editor and the stored revision editor accept the same `(template-edit pattern replacement)` value. For example, after the harness installs its conditional plan, this edit keeps the quoted milestone from the inner branch:

```hy
(setv change '(template-edit
                (if (= (goal) (? task))
                  (if (contains? files "value.hy") (select! (? plan)) (select!))
                  (select!))
                (select! (? plan))))
(setv proposal (hy.as-model `(edits (edit-form "project-strategy.arti" ~change))))
;; Alternatively, on a pinned stored revision:
(setv child (.edit space pinned change))
```

`lower-template-edit` searches the parsed form, not the source text. It requires exactly one matching subtree and returns its path, the actual old form, and the filled replacement. A stale pattern or a second match stops the edit. Git splices only the matched source span; the store compiles the child before committing it.

Run the examples and tests from this directory with Hy installed.

```sh
hy self_edit.hy
hy process.hy
hy -m unittest test_prog test_mail test_process
```

## Run a sample with Articoder

From the repository root, start Hy with the samples on the import path.

```sh
PYTHONPATH=abstract hy
```

Import `coder` from `coder` to load the checked agent in `coder.arti`. For the function repair, import `seed`, `gap-at-three`, and `shift` from `self_edit`. Set `goal` to `{:initial seed :contract "Return 5 at 3." :examples [[[3] 5]]}` and create `repo` with `(repository None goal)` from `programs`.

Bind the repository's `:judge` to a function of `revision` and `goal` that calls `gap-at-three` on the revision's `:form`. Return `[]` for `None` or the gap as a failure string in a list. Bind `:edit` to a function of `repo`, `goal`, and `diagnosis` that shifts the current form by `(int diagnosis)` and returns a revision with `:form` and `:source`. Use `source-of` from `agent_forms` to serialize the form. Run `(coder repo goal)` and read the repaired form with `(get repo :history -1 :form)`.

To develop an Articoder agent, start `history` with a quoted `defagent` and call `(develop! history judge edit fuel)`. Have `judge` run each candidate on a fresh fixture repository using `compile-agent`. Return `None` when the trial passes or evidence when it fails. Use the form from `(active history)` in the next trial.
