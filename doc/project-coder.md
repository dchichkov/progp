# Develop a project milestone

Run the project coder from the repository root. It works on a pinned Git revision and can publish the tested change for review.

## Develop a milestone from the project documents

`(read-file repo "README.md")` reads the text of a tracked file at the Git commit captured when the repository value was created. Forks inherit that commit. A coder can use this expression wherever its harness accepts evidence, including `(context (read-file repo "GUIDELINES.md") (diagnose repo))`. The working directory can have later edits. Reads still resolve to the original blob. The reader accepts regular UTF-8 files up to 128 KiB.

The Hy agent `project-coder` takes a goal and the committed project documents. By default it reads `README.md` and `GUIDELINES.md` when present. Repeat `--doc PATH` to select a different set. Its model interface uses bare Lisp expressions. For example, a planner can inspect source before choosing a milestone.

```clojure
(inspect ["releases.hy" "test_releases.hy"])
(milestone "Find the nearest shared revision, including the case of unrelated roots."
           ["releases.hy" "test_releases.hy"]
           "Use the shared revision as the base of a diff.")
```

Each expression is a separate reply. The agent asks for an `(acceptance "test_name.hy" "…")` and runs it on the base commit. A failing assertion establishes the missing behavior. An import error or an unexpected exception sends the test back for correction. The agent then freezes the test. An `(edits (replace "path.hy" "unique old text" "new text") (create "other.hy" "source"))` reply can change several files together. A fresh Hy interpreter runs the acceptance test, followed by the base revision’s top-level `test_*.hy` and `test_*.py` modules. When the selected documents include `GUIDELINES.md`, the final `(review "specific observation" 8)` records a qualitative judgment alongside the test results.

To rehearse a bootstrap offline, start from the standard `coder.arti`. The fixture proposes a one-counterexample first attempt and preserves the full diagnosis on retry. Its acceptance test runs the real coder, records both repair prompts and checks the result. Project-level CI uses the active Hy installation and currently requires `sandbox-exec`.

```sh
hy project_agent.hy --fixture --out .articoder-runs/rehearsal --branch articoder/rehearsal
git diff HEAD...articoder/rehearsal -- coder.arti test_coder_retry.hy
```

For a live milestone, sign in once with `codex login`, then give Sol a goal from the project directory. The default uses the ChatGPT plan even when `OPENAI_API_KEY` is set. Use `--api-key` or `--key-file PATH` to select API billing explicitly.

```sh
hy project_agent.hy \
  --goal "Take one testable step toward the revision operations in the language design" \
  --doc doc/language-design.md --doc GUIDELINES.md \
  --out .articoder-runs/first --branch articoder/first
```

Desktop, including reopened chats and `(code-status)`, reads run status from `report.json`. The worker publishes a running report and replaces it atomically when it finishes. The run directory records the base commit, backend, test evidence and any proposed follow-up in `report.json`. Subscription receipts include the token counts reported by Codex. Their `estimated_usd` is `null` because the plan supplies no per-call dollar price. The agent checks that the frozen acceptance suite runs the same number of cases before and after the edit and that all base regressions still pass. It writes the verified `change.patch` and, when requested, publishes it to a local review branch. Each invocation needs a fresh output directory. The historical fixture can be replayed with `hy project_agent.hy --fixture ancestor --ref 18307df --out .articoder-runs/ancestor`.

A second run can take its goal and exact starting commit from the previous report. Even if the review branch moves, `--after` uses the recorded commit. For a patch-only report, apply and commit the patch first. The default target in that case is `HEAD`. An explicit `--ref` selects another target. The harness checks ancestry and patch presence before calling the model.

```sh
hy project_agent.hy \
  --after .articoder-runs/first/report.json \
  --out .articoder-runs/second --branch articoder/second
```

The target commit supplies the code being developed and tested. To run a reviewed change to the project driver itself, launch `project_agent.hy` from a checkout containing that change.

In the first two live milestones, Sol wrote `(common-ancestor store left right)`, then used it to implement `(revision-diff store left right)`. Both functions are available from `releases.hy`. The latter returns the common base ID and two ordered lists of unified-diff lines, one for each tip. Its acceptance test opens SQLite in query-only mode to check the read-only contract. The next goal Sol recorded was a three-way merge preview that reports conflicts.

A single milestone uses up to seven planning, test, edit and review calls, plus up to four requested source excerpts per stage response, a correction for an invalid range, and any model-facing cost checks. The reader accepts one Lisp reply of up to 65,536 characters. The checked program and revision readers accept program forms up to the same size. The restricted revision grammar also limits the alphabet and allows at most 32 opening parentheses. API requests also set a 4,096-token output limit. Candidate tests run in a temporary checkout, read-only to the child interpreter, with private scratch space and network access disabled. The implementation currently targets projects with this repository’s top-level unittest layout. Passing establishes the behavior exercised by those tests. Choosing which review branch to integrate remains a project decision.

## Find code before choosing edit files

The planner may emit one lookup before its usual source inspection and six-file milestone selection. Both forms also work inside a checked project strategy.

```lisp
(project-find-regexp "study-review|usage-review")
(xref-find-definitions "publish-review")
```

Each result is a list of up to 24 locations, ordered by path. A location is `[revision path line preview]` with a one-based line and up to 180 characters of source. The regexp uses Git’s extended regular expressions and returns the first match per file. Definition lookup uses exact source spelling for top-level declarations and their direct methods in Hy, Articoder and Python. Both read regular UTF-8 text files within the project’s pinned source grant.

A checked program can read a location directly. With a known match, this expression returns five lines from its definition. A search with no matches returns an empty list.

```lisp
(source (car (xref-find-definitions "publish-review")) 5)
```

## Read process output in a checked strategy

Project strategies bind `process-lines` to the run's pinned checkout. They also provide `len` as an alias for `length` and `first` as an alias for `car`. `count` is an alias for `length` that takes exactly one list argument, as in `(count files)`. The same bindings are available to standalone checked programs through `(process-bindings checkout)` from `process_lines.hy`:

```lisp
(defprog count-forms []
  (length (process-lines "git" "ls-files" "*.arti")))
```

`process-lines` returns a list of strings. `git ls-files` returns tracked paths and accepts project-relative pathspecs, including globs and spaces, with an optional `"--"` before them. `printf` accepts only one or more `%s` directives, each immediately followed by a literal newline or the two-character `\n` escape. Pass operands as separate strings, for example `(process-lines "printf" "%s\n%s\n" left right)`. Blank output lines are preserved. Neither command uses a shell. Other commands and options are rejected, and calls honor the active run deadline. `length`/`len` return `0` for an empty list; `car`/`first` return `None`. Both pairs treat `None` as an empty list and reject other non-list arguments.

## Project coder context

When the edit request offers a named template for a selected strategy, match the Lisp form instead of counting subtree indices. For example, if `(select!)` occurs exactly once:

```lisp
(edits
  (edit-form "project-strategy.arti"
    (template-edit (select!)
      (select! (quote (milestone "claim" ["value.hy"] "next goal"))))))
```

A template must match exactly one subtree. Use `(? name)` to capture a subtree in the pattern and reuse it in the replacement. Indexed edits remain available when you need to identify a specific occurrence.

The project coder builds an immutable context for each call. Its ordered prefix contains the protocol and stage contract. Planning sees an index and excerpt of long documents. For a large source file, planning gets line-numbered definitions when they fit in less space. A context read retrieves the original lines. The ordered prompt places shared project evidence before the goal, actor and retry details so coders working on the same files can reuse a longer prefix. Test generation sees signatures for large source files where available. A test repair gets the previous test, milestone and extracted diagnostic, with references to the original evidence. Editing keeps the selected source and frozen acceptance test. Review gets the patch, milestone and guidelines. A model can request an original excerpt with `(context-read "sources" "chat_agent.hy" 1 30)` or `(context-read "test_error" "" 20 10)`. Reads start at line 1 or later and return up to 80 lines. Each stage response can request four excerpts. The latest includes the remaining read allowance, and earlier pages stay in context. An invalid range gets one correction in that stage and consumes no excerpt. Compact edit sources include numbered definition lines. Planning indexes, initial test signatures, and compact edit indexes may also include `locations` alongside the unchanged `definitions`. Each `[name, line]` pair points to a one-based line in the original file; top-level public declarations come before public methods, and repeated names retain distinct line numbers. For example, a `["commit", 87]` entry in `prog_store.hy` can be read with `(context-read "sources" "prog_store.hy" 87 1)` to retrieve the original line. After an exact replacement fails, the next attempt gets the match count or rejection reason and up to 12 KiB from the affected pinned file. The excerpt extends the view already selected for the call, including any compacted fields.

A small work inspection such as `(inspect (progress) (step) (todo))` returns its Lisp values inline. When the combined result exceeds 4 KiB, the planner keeps short answers visible and receives references to larger results. Use `(context-read "work" "(todo)" 1 1)` for the first page of a referenced TODO result and follow `next_start` for more. A page contains up to 1,024 characters, with up to eight pages per read. Original results remain available in the pinned context.

The default cost check starts at **16,000 estimated input plus reserved output tokens**. Articoder sends the model a small field profile. The model must return `(confirm "exact-view-hash")`, `(compact ["sources"])` or `(cancel)`. If the compacted view still reaches the confirmation threshold, the model must confirm its new hash or cancel. The operator can set `--confirm-tokens` and `--context-tokens` on the project runner. The default per-request ceiling is **131,072 estimated tokens**, including reserved output. A project request can exceed 96 KiB. Byte counts remain visible in the audit. Before rejecting an oversized milestone edit, the coder can replace pinned sources with a definition index and read back original lines. Normal calls reserve 4,096 output tokens and the cost check reserves 256. The API adapter enforces output limits. Subscription reservations are planning estimates.

For an entire invocation, add `--run-tokens 1_000_000 --run-seconds 3600` to the project command. Both allowances are optional. Nested milestones, parallel workers, cost checks and optional mail review share the balance and deadline. Each call reserves its estimated input plus output allowance, then settles against provider-reported input plus output. When usage is missing, the reservation stays charged. A provider can report more tokens than the estimate. This is admission control for future calls. The runner also bounds CI and provider waits by the remaining wall time and checks the deadline before publishing.

Agents can ask for `(inspect (budget) (cost))`. The budget shows charged, reserved and remaining tokens and seconds left. The cost shows calls, total input, cached input, uncached input, output and total tokens for the project milestone and its children. Cached input is a subset of input. An unreported amount appears as `None`. The project report includes actual elapsed seconds. Each call’s input, reply and provider usage are in the activity journal, including mail review calls.

Use the same operations from Hy. The following example runs inside a coder with a journaled `run` and an open mail database. The caller commits the addressed delivery with the enclosing mail transaction.

```clojure
(import coder_context :as ctx)
(import project_agent [summarize-context])

(setv evidence (ctx.context "Articoder" "Repair the test"
                 {"milestone" claim "test_error" traceback "previous_test" test-source}))
(setv brief (ctx.compact evidence :test_error "diagnostic"))
(ctx.inspect brief :test_error)
(ctx.profile brief)
(ctx.expand brief :test_error)
(ctx.prefix-diff (ctx.profile evidence) (ctx.profile brief))

(setv selection (ctx.select brief [:milestone :test_error])
      handoff (summarize-context run selection "Explain the failed test" 400))
(with [mail]
  (setv message (ctx.deliver mail event-id coder reviewer handoff)))
(setv received (ctx.receive mail reviewer message))
(ctx.expand received :test_error)
```

`ctx.put` derives a context with a replacement field. `ctx.ref` names the exact view. Journaled model calls save the fields, renderings and profile before transport. Trusted harness code can reopen one with `(ctx.load db ref)`. Addressed agents use `ctx.receive`, which checks the inbox and handoff receipt. Pass `:summary-only True` to `ctx.deliver` to share just the summary. Model summaries have their own profiled call and are reused for the same selection, purpose and budget within a run. Extracting an error, reading a saved field or expanding a view requires no inference.

```sh
python activity.py RUN/activity.sqlite3 --context
python activity.py RUN/activity.sqlite3 --context --id CALL_ID
```

The call profile includes the known transport instructions, prefix text and hashes, the first changed prefix component since the preceding coder call, and byte counts per field. Source and document entries also show member sizes. Token estimates use one token per three UTF-8 bytes, rounded up. The run profile groups estimates and reported usage by stage, including cost checks and summaries. Provider input, output and cached input are aggregate observations. Unknown usage is left empty. The provider can add its own context and does not identify cached fields.

Add `--ci-workers 4` to split independent test modules across four isolated processes. Project forks in the same invocation share those slots. An explicit `--ci-workers 1` serializes checks across forks. By default each check runs its modules together. For suites that rely on shared module state or test order, keep them together. All groups must finish within the same stage and run budgets. The runner still verifies the acceptance test before and after the edit and runs the full regression suite.

Add `--share-baselines` when several coders in one invocation start from the same repository and commit. Coders checking the same ordered modules with the same worker count join an active baseline or reuse its passing result. Each checkout must still be clean at the pinned commit. The report records `baseline_disposition` as `executed`, `joined` or `reused`. Failed checks can be retried. Edited candidates always run their own acceptance and regression checks. The shared results expire when the invocation ends.

A single-module CI run has a 60-second deadline. A multi-module suite receives eight seconds per module, bounded between 180 and 600 seconds. The runner enforces the same test and isolation requirements at each size.

## Navigate a project turn

A planner can search an explicitly pinned document, including large feedback files. `occur` returns up to 24 matching lines in document order, using a case-insensitive extended regexp. Both the model turn and checked project strategies accept the following expression.

```lisp
(source (car (occur "prefix caching" (document "FEEDBACK.md"))) 5)
```

Use `(occur ...)` alone to inspect the matching locations. An empty list means the document has no matches. A missing document produces an error. Model navigation shares the four-excerpt allowance with `context-read`.

In a repair turn, `(next-error failure)` returns the innermost traceback frame with a readable, selected source location. `(source (next-error failure 1) 3)` follows the next such frame. A checked strategy can pass a diagnostic string or a CI result containing a `log`. Frame numbers start at zero. The location refers to source at the pin, so a line in a failed candidate may have moved.

`(apropos "review")` lists matching callable grants. `(describe-function "obtain-review!")` returns the bound function’s arguments and a Lisp usage example. Both forms work inside checked project strategies. The model can issue each once per stage response.

Edit requests display `(edit-budget :remaining 12)` for a fresh proposal. On a retry, `:amend-remaining` shows how many further changes fit on top of the failed candidate. An explicit document grant also applies when project search encounters that file.

## Replay one turn

In Hy tests, `project_fixture.recorded-turn` runs a single harness turn with scripted provider replies. It returns the parsed answer and the ordered prompts, so a test can inspect exactly what the coder saw.

```hy
(import project_fixture [recorded-turn])

(setv [answer prompts]
  (recorded-turn "test"
    ['(context-read "sources" "value.hy" 1 1) '(done)]
    "Return (done)." {"sources" {"value.hy" "(defn value [] 7)"}}))
```

While a project run is active, a subscription timeout retries the exact rendered request once. Each attempt must obtain its own call, token and wall-time allowance. The report records both attempts and links the retry to the first journal entry. Completed board deliveries and baseline checks are outside this retry. A second timeout ends the request.
