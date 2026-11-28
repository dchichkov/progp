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

Run the example and its tests from this directory with Hy installed.

```sh
hy self_edit.hy
hy -m unittest test_prog
```
