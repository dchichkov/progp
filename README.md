# Articoder Programming Language

**Articoder is a Lisp-inspired program-processing language for continuously self-programming systems.** Programs, agents, repositories, executions and development processes are first-class computational objects. Synthesis, debugging, versioning, evaluation, learning and deployment are ordinary operations of the language.

*Lisp is for processing lists. Articoder is for processing programs.*

Articoder explores what happens when **artificial programmers are themselves programmable objects**. In this proposed language, the same operations that an agent uses to repair a program would let another agent inspect, fork and improve the repair process.

## Installation

Articoder runs from a Git checkout and requires Git and Python 3.10–3.15. Clone the repository and create a virtual environment. If your Python command is `python3`, use it in place of `python`.

```sh
git clone https://github.com/dchichkov/progp.git
cd progp
python -m venv .venv
```

Activate `.venv` in your shell. [Activation commands by shell](https://docs.python.org/3/library/venv.html#how-venvs-work)

Install Hy and verify the setup with the offline coding harness.

```sh
python -m pip install hy==1.3.1
hy coder.hy --fixture
```

The fixture starts with a failing clamp function, applies a fixed repair, and prints `PASS (6/6)`. The serial clamp harness and the project bootstrap both use your ChatGPT subscription by default for live proposals.

## Foundational design principles

- **Programs as data.** Lisp-style homoiconicity gives an agent access to the forms that make up a program. It can inspect, compose and rewrite them.
- **Agents as programs.** An agent has inspectable control flow, tools and dependencies. It can be composed, versioned and transformed like any other program.
- **Repositories as values.** Creating a repository, forking a branch, merging changes and selecting a revision are elementary operations.
- **Development as computation.** Synthesis, debugging, testing and deployment are operations a program can invoke.
- **Learning as program transformation.** Code synthesis, optimization, reinforcement learning and distillation can each produce a new implementation of the same behavioral specification.
- **Continuous execution.** Development happens within the lifetime of a running system. A missing capability can trigger synthesis at the point of use.
- **Recursive programmability.** Agents can develop other agents, including the coding harnesses that direct their own work.

## Articoder — a first glimpse

The serial coder, parallel coder and researcher run in the Hy/Python prototype. The continuously running system is a design sketch.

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

### Run the coding harness

For a live clamp repair using your ChatGPT plan, sign in to a recent Codex CLI with `codex login`, then run `hy coder.hy`. Articoder sends the goal and failing examples to an ephemeral `codex exec` session. It validates the returned Lisp form and runs the six tests locally. The subscription backend supplies a short Articoder instruction and disables apps, plugins, and bundled skills for that request. The model returns one bare S-expression as text. Codex wraps the reply and usage counters in local JSON events. Input usage includes the surrounding Codex session context.

To run the same repair in the Codex terminal UI, activate the virtual environment from installation and run:

```sh
python -m pip install 'websockets>=15,<17'
python codex_tui_fixture.py
```

The terminal UI starts a clamp repair on launch. Send ordinary text for a conversation with Articoder, enter `clamp` for another repair, or pass `--fixture` at launch for the offline demo. Each live chat message runs a Hy `chat` turn through the signed-in subscription backend. Each Desktop chat ID identifies one private Articoder mail thread. The first message starts the thread. Each follow-up links to the preceding message, and the agent’s `send!` reply links to the request it answers. The mail bodies are symbolic, such as `(chat-message (ref "…"))` and `(chat-reply (ref "…"))`. Chat text is stored separately by message ID. Articoder freezes the incoming notice, supplies recent exchanges from its parent chain, validates the model’s addressed reply, and renders the delivered text. Desktop reads completed exchanges from that same thread when reopening a chat. Existing saved conversations acquire mail history when first read. Explicit operator forms still use the operator bridge.

Every model turn receives a Lisp `(capabilities …)` menu for the current chat. Ask “What can I do here?” to discover the available operations, or “What’s on the review board?” to read the latest public posts. `(inspect harness)` shows the same menu directly. The coding actions reflect the chat’s write permission.

Ask “Introspect the running harness” for a model-assisted inspection, or send an expression directly for its exact value. Direct evaluation runs locally and delivers the result through the chat’s mail thread.

```lisp
(inspect harness)
(inspect coder)
(inspect chat)
(inspect thread)
(eval (run-clamp (min upper (max lower value)) 9 0 5))
(eval (source "programs.hy" 1 12))
```

The clamp expression returns `5`. `(inspect coder)` returns the loaded agent definition. Chat opens with workspace-write access. To review a change in progress, ask in ordinary language or use the same Lisp forms sent to the model.

```lisp
(eval (changes))
(eval (diff "coder.arti" 1 40))
(eval (source "coder.arti" 1 20 "HEAD"))
(eval (revisions))
```

`working` is the default for `files`, `changes`, `diff` and `source`. It includes staged and unstaged edits as they appear on disk, deletions, and new nonignored project source. The visible file types are `.hy`, `.arti`, `.py` and `.md`. Hidden paths and symlinks stay private. Supply a quoted commit or branch for a stable view. A revision diff uses its first parent. Each source or diff result identifies its view and commit in the chat.

Ask for a specific change or send `(code "Describe the change")`. The project coder pins the visible working source, including uncommitted edits, and works in its own checkout. To start from a particular revision, use `(code "Describe the change" "main")`. During the run, `(eval (changes draft))` and `(eval (source "coder.arti" 1 20 draft))` read the latest coder checkout for **this chat**. The open coding turn streams planning, test, edit, and CI stages from the run journal. Reopening the chat restores those stages and the final result, including rejected edits. The checkout remains available after the run. `(code-status)` reports progress and the passing branch and commit. The operator can merge that branch and restart the listener to activate the change. Selecting read-only access retains inspection and status and disables new coding runs.

For a desktop SSH adapter, the remote process can serve the same live handler on a private Unix socket. For example, after creating a private state directory:

```sh
mkdir -p -m 700 .articoder-runs/desktop
python codex_tui_fixture.py --desktop-home .articoder-runs/desktop --desktop-socket .articoder-runs/desktop/rpc.sock
```

Point the SSH endpoint’s Codex app-server proxy at that socket. The desktop state directory holds chat history and the model activity journal. Reconnecting with the same state directory restores the conversation.

To run the clamp example with an API key, set `OPENAI_API_KEY` in your environment and run the harness from the repository directory.

```sh
hy coder.hy --api-key
```

The harness calls Sol through the OpenAI Responses API. To read the key from a file instead, run `hy coder.hy --key-file /path/to/key`.

The task is to clamp an integer to an inclusive interval. The starting revision, `(max lower value)`, returns 9 for an upper bound of 5. In `programs.hy`, the goal holds a quoted starting form and six input/output examples. The harness tests the form, asks Sol for a revision, reads the returned S-expression as data, and walks it with bindings for the three parameters and two operators. Each run prints revision hashes, diagnoses and test results. The revision history lives in memory for the duration of the run. Python handles the command-line options and the API request.

The API-key clamp harness allows at most three model requests, each with a 4,096-byte prompt limit and 1,024 output tokens. The program prints usage and estimated cost for each response. At the documented standard rates of $2 per million input tokens and $10 per million output tokens, even three full requests would cost about $0.06 or less. Each invocation starts a fresh run. A harness that explicitly requests file evidence can use up to 96 KiB of input on that request. [GPT-6.2 Sol pricing](https://developers.openai.com/api/docs/models/gpt-6.2-sol)

A live Sol run repaired the two upper-bound failures with `(min upper (max lower value))` on its first proposal. All six cases passed. The API reported 105 input tokens and 11 output tokens, for an estimated $0.00032.

### Fork, evaluate and select

**A massively parallel coding harness** runs that same coder on independent forks and selects the result that best meets the goal.

```lisp
(defagent parallel-coder [repo goal n]
  (best
    (parallel-map
      (fn [branch] (coder branch goal))
      (fork repo n))
    (evaluator goal)))
```

Run `hy parallel.hy --fixture` for an offline check or `hy parallel.hy --key-file /path/to/key` for three live Sol workers. Each in-memory fork starts from the same revision of a median-of-three function. Five visible cases guide repair. The evaluator then checks all 125 triples of integers from −2 to 2, including every permutation and tie pattern. A fork must pass every case to qualify. Fewer `min`/`max` operations win, then lower estimated development cost, then fork order. The winner carries its parsed form, parent source, rank, inference policy and call records. The parent repository keeps its starting revision.

To give serial and parallel coders equal provider-call limits, import `CallBudget` from `inference` and attach a fresh budget to each starting repository with `(setv (get repo :budget) (CallBudget 3))`. All forks of that repository share the three calls. Each attempted provider invocation spends one slot, including attempts that raise an error. Token usage and cost are reported separately.

**The model emits Articoder directly.** The Responses request disables tools and asks for one bare Lisp form. The connection reads a single assistant text reply and passes its source to the Hy reader. Before admitting a form, the reader checks the goal's parameter names, the allowed operators and their arities. A malformed text proposal supplies a diagnostic for the next repair attempt. A tool-call response fails the fork. The grammar check takes place locally after generation. [Responses API text formats](https://developers.openai.com/api/reference/resources/responses/methods/create)

For example, all three live workers independently returned this exact expression on their first proposal:

```lisp
(max (min left middle) (min (max left middle) right))
```

| Sol model | Effort | Served tier | Input / output tokens | Request latency | Estimated USD |
| --- | --- | --- | ---: | ---: | ---: |
| GPT-6.2 Sol | Low | Standard | 146 / 19 | 1.66 s | $0.000482 |
| GPT-6.2 Sol | Medium | Standard | 144 / 19 | 1.19 s | $0.000478 |
| GPT-6 Sol | Low | Flex | 145 / 65 | 4.31 s | $0.000470 |

In this run, all passed 125/125 held-out cases with four comparisons. Flex supplied the least expensive copy of revision `7f69788ae2fe`. The Medium Standard worker returned it first. The three requests together took 4.32 seconds wall time and cost an estimated $0.001430.

Workers take a Hy policy value such as `{"model" "gpt-6-sol" "effort" "low" "tier" "flex" "cache_key" "articoder-median-v1"}`. The request puts shared instructions and grammar first and branch-specific advice last. The rate card in `inference.hy` prices ordinary input, cached reads, 30-minute cache writes and output separately using the served tier when reported. These short prompts produced zero cache reads and writes. The documented minimum cacheable prefix is 1,024 tokens. [Pricing](https://developers.openai.com/api/docs/pricing) · [Prompt caching](https://developers.openai.com/api/docs/guides/prompt-caching)

Flex uses GPT-6 Sol because GPT-6.2 Sol offers other service tiers. Realtime would require a separate session transport and a compatible model. The prototype measures end-to-end request latency on the Responses API. With three forks and three proposals per fork, a live parallel run issues at most nine requests. [Flex availability](https://developers.openai.com/api/docs/guides/flex-processing) · [Realtime sessions](https://developers.openai.com/api/docs/guides/realtime)

### Test and release a revision

A release policy is a Hy program. `deftests` gives a name to a suite of examples. Each clause pairs a symbol with an expression that produces test cases. `defrelease` expands to a function that runs that suite and activates the exact revision it tested.

```lisp
(deftests median-checks median-goal
  (examples  (get median-goal :examples))
  (orderings (get median-goal :holdout)))

(defrelease ship-median "local" median-checks)

(setv base (commit! store median-goal '(max left middle))
      candidate (commit! store median-goal winner base)
      expected (version store "local" "median"))
(ship-median store candidate expected)
((pin store "local" "median") 9 1 5)
```

Here `winner` is a value returned by `parallel-coder`. A quoted Articoder form works too. The last expression returns 5. The persistent revision ID hashes the program name, ordered parameters, canonical form and parent revision. The short digest printed by the coding harness identifies source alone. Two branches can therefore preserve distinct histories even when they arrive at the same form.

Run the example from this directory. The default release uses the recorded Sol winner and works offline.

```sh
hy median_release.hy release
hy median_release.hy status
hy median_release.hy call 9 1 5
hy test_releases.hy -v
```

Try `hy median_release.hy release --form '(max left middle)'` to submit a regression. The command prints a candidate ID, shows the failed checks and exits with an error. The active median continues to return 5. Use `show REVISION` to inspect the stored form, parent chain, test definitions and failures. Use `rollback REVISION` to reactivate a previous deployment in the same environment. To generate a new candidate with the parallel harness, use `release --key-file /path/to/key`.

The store defaults to `articoder.sqlite3` in the working directory. Pass `--store PATH` before the command to select another store. CI evidence is keyed to the revision and the suite definition. Deployment checks that evidence and the expected active revision in one SQLite transaction. Concurrent publishers starting from the same active revision cannot overwrite one another. New calls resolve the updated route, and a callable already obtained through `pin` keeps its selected form. Deployment and rollback events survive process restarts.

### A program puts itself through CI

In a deployed Articoder form, `self` is an immutable reference to the revision pinned for this call. It can be bound with `let`, passed to another operation, or returned as a value. The runtime supplies the environment and test suite from the deployment that launched the call. This keeps an older invocation tied to its own revision and release policy even if the active route changes.

This is the executable body in `self_release.hy`. The original median uses five comparisons. On its first live call it submits a four-comparison implementation of itself.

```lisp
(do
  (ci! self)
  (let [next (revise! self '(max (min left middle) (min (max left middle) right)))]
    (do (ci! next) (deploy! next)))
  (max (min left middle) (max (min left right) (min middle right))))
```

In a live call, `revise!` commits the quoted form as a child and returns its revision reference. `ci!` runs the inherited suite and returns a report. `deploy!` requires a passing report for that exact revision and suite, and checks that the caller's pinned revision is still active. The current call finishes on its original form. The next call resolves to the child. Calling `(deploy! self)` on an already active revision is idempotent.

Inside a CI example, `(ci! self)` returns a receipt with `:status :running` for the enclosing check. A child proposal gets its prospective content address, a check of that child returns `:deferred`, and deployment returns the target reference. These operations leave the revision store and live route unchanged during the example. The enclosing CI run records its verdict after evaluating the cases.

Run `hy self_release.hy` for an in-memory demonstration using all 130 median checks. The coding harness still requests the smaller arithmetic grammar for scalar repair tasks. Running stored revisions also supports `self`, `let`, `do` and the lifecycle forms above.

### Inspect a revision from Lisp

A running program can inspect its pinned `self`, its ancestors, and children returned by `revise!`. The same expressions work from the command line. After `hy median_release.hy release`, try:

```sh
hy median_release.hy inspect '(source self)'
hy median_release.hy inspect '(let [prev (parent self)] (diff prev self))'
hy median_release.hy inspect '(evidence self)'
```

| Form | Returned value |
| --- | --- |
| `(source self)` | The parsed Lisp form, as data. |
| `(parent self)` | A revision reference usable in another form, or `None` at the root. |
| `(diff (parent self) self)` | A list of subtree replacements with `:path`, `:before` and `:after`. Paths use zero-based child indexes, including the operator at index 0. A change of arity replaces the enclosing subtree. A root compares against empty source, and identical forms return an empty list. |
| `(evidence self)` | Completed CI reports with suite ID, pass status, and case and failure counts by group. An unchecked revision returns an empty list. |

The command opens SQLite read-only. It defaults to the active local median; pass `--revision ID` to inspect a saved revision, including a researcher’s coder. During CI, introspection can read a prospective child's source and parent from memory before that child has been committed.

In Hy, `(revise-subtree! store id path before after)` in `releases` uses the same paths as `diff`. It checks the old form, validates the edited program and returns a child revision ID. For example, `(revise-subtree! store id [0] 'max 'min)` replaces the root operator. Given two tips, `(merge-preview store left right)` returns their common base, the combined form for a clean merge, or the paths and subtrees in conflict. The preview leaves the store untouched.

### A coder edits its own definition

`evolve-coder!` is a Hy macro available in Articoder plans. Each round looks up the coder at the current revision and gives it the first failing benchmark goal. That coder edits the repository containing its own definition. The next round loads the child revision.

```lisp
(defmacro evolve-coder! [repo suite]
  `(until (satisfies? ~repo ~suite)
     ((agent-at ~repo 'coder) ~repo (first-failing-goal ~repo ~suite))))

(defagent evolve [repo suite]
  (evolve-coder! repo suite)
  repo)
```

Run `hy evolve_coder.hy --fixture` to watch two generations. The benchmark asks the coder to repair clamp and median in one model call each, then checks the resulting programs on held-out inputs. The fixture starts with an editor that sends examples. Its first child sends one counterexample and passes clamp. That child edits itself to send the full diagnosis and passes both tasks. Each definition is stored in SQLite with its parent. The run allows three edits to the coder and shares a 32-call budget across editing and benchmarking. The fixture supplies deterministic Lisp replies. Omit `--fixture` to try the same experiment on the subscription backend.

### A researcher revises the coder

The researcher gives Sol the original coder as Lisp data. Two independent forks propose complete replacements for that definition. In the first live experiment, one fork changed a single expression in the repair loop:

```lisp
(defagent coder [repo goal]
  (until (satisfies? repo goal)
    (revise! repo goal (first-failure repo))
    (test! repo))
  repo)
```

The original in that experiment sent `(diagnose repo)`, which includes every failure. This fork sends the first failure. The other fork proposed two stages: try one repair with a single failure, then retry with all failures and visible examples. The harness grammar supports `unless`, `until`, testing, repair and composition of evidence. A returned definition is checked against that grammar, stored with its parent revision and executed on a fresh repository for each trial.

The researcher benchmarks the incumbent and each distinct variant on clamp and median, then runs the strongest challenger and incumbent on two fresh tasks. Both finalists get the same Sol model, reasoning setting, prompt and output limits, and three repair calls per task. Each sees its own failure evidence. Private test cases stay in the evaluator. Ranking uses tasks solved, then fewer requests, then lower estimated cost. An exact final tie keeps the incumbent.

| Confirmation on second-smallest-of-four and guaranteed payoff | Solved | Repair calls | Input / output tokens | Estimated cost |
| --- | ---: | ---: | ---: | ---: |
| Original coder | 2/2 | 2 | 284 / 44 | $0.001008 |
| First-failure coder | 2/2 | 2 | 238 / 44 | $0.000916 |

Both passed 625 private cases per task. The measured gain was 46 input tokens across those two repairs. The whole experiment, including the two harness proposals and the search trials, cost an estimated $0.006342. More tasks and repeated runs would be needed to tell how often the smaller diagnosis helps.

```sh
hy researcher.hy --fixture
hy researcher.hy --key-file /path/to/key
hy test_researcher.hy -v
```

The fixture exercises the loop offline and produces a tie. The live command issues at most 32 small requests. Each completed experiment saves the candidate revisions and a report in `articoder.sqlite3`, including per-task results, inference usage and the winner's full ID. To use the selected coder in Hy, import `load-agent` from `agent_forms` and call `((load-agent store winner-id) repo goal)`. Selection leaves the choice of deployment to the caller.

### Publish a winner to Git

The serial and parallel harnesses load the checked-out `coder.arti` at startup. An experiment started from a clean checkout records its Git commit in the SQLite report. Given a run number with a winning challenger, the publisher creates a local review branch from that commit. Run these commands in the repository root, replacing `RUN` with the run number and `BRANCH` with the name printed by the publisher.

```sh
hy git_publish.hy RUN
git diff main...BRANCH -- coder.arti
git switch BRANCH
hy -m unittest test_releases test_researcher test_git_publish
hy coder.hy --fixture
```

Publishing uses a private Git index. The branch contains the winning form in `coder.arti`; its commit message records the incumbent, winner, benchmark scores and base commit. Repeating publication returns the existing commit, and a branch edited during review stays protected. After review, `git switch main` and `git merge BRANCH` make the winning coder available to new harness processes. SQLite continues to hold experiment history and local deployment routes.

For a report created before Git integration, supply `--legacy-base COMMIT`. The publisher checks that the commit contains the benchmarked incumbent and marks the base as reconstructed. A run made in a dirty checkout can still be benchmarked locally; start a fresh run after committing the inputs to obtain a publishable result.

### Develop a milestone from the project documents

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
  --goal "Take one testable step toward the revision operations in README.md" \
  --out .articoder-runs/first --branch articoder/first
```

Desktop, including reopened chats and `(code-status)`, reads run status from `report.json`. The worker publishes a running report and replaces it atomically when it finishes. The run directory contains the base commit, backend, test evidence and proposed next goal in `report.json`. Subscription receipts include the token counts reported by Codex. Their `estimated_usd` is `null` because the plan supplies no per-call dollar price. The agent checks that the frozen acceptance suite runs the same number of cases before and after the edit and that all base regressions still pass. It writes the verified `change.patch` and, when requested, publishes it to a local review branch. Each invocation needs a fresh output directory. The historical fixture can be replayed with `hy project_agent.hy --fixture ancestor --ref 18307df --out .articoder-runs/ancestor`.

A second run can take its goal and exact starting commit from the previous report. Even if the review branch moves, `--after` uses the recorded commit. For a patch-only report, apply and commit the patch first. The default target in that case is `HEAD`. An explicit `--ref` selects another target. The harness checks ancestry and patch presence before calling the model.

```sh
hy project_agent.hy \
  --after .articoder-runs/first/report.json \
  --out .articoder-runs/second --branch articoder/second
```

The target commit supplies the code being developed and tested. To run a reviewed change to the project driver itself, launch `project_agent.hy` from a checkout containing that change.

In the first two live milestones, Sol wrote `(common-ancestor store left right)`, then used it to implement `(revision-diff store left right)`. Both functions are available from `releases.hy`. The latter returns the common base ID and two ordered lists of unified-diff lines, one for each tip. Its acceptance test opens SQLite in query-only mode to check the read-only contract. The next goal Sol recorded was a three-way merge preview that reports conflicts.

Each run handles one milestone with up to seven planning, test, edit and review calls, plus one optional context read, one correction for an invalid read, and any model-facing cost checks. Each project prompt can include up to 96 KiB. The reader accepts one Lisp reply of up to 65,536 characters. API requests also set a 4,096-token output limit. Candidate tests run in a temporary checkout, read-only to the child interpreter, with private scratch space and network access disabled. The implementation currently targets projects with this repository’s top-level unittest layout. Passing establishes the behavior exercised by those tests. Choosing which review branch to integrate remains a project decision.

### Project coder context

The project coder builds an immutable context for each call. Its ordered prefix contains the protocol and stage contract. Planning sees an index and excerpt of long documents. Test generation sees signatures for large source files where available. A test repair gets the previous test, milestone and extracted diagnostic, with references to the original evidence. Editing keeps the selected source and frozen acceptance test. Review gets the patch, milestone and guidelines. A model can request an original excerpt once per run with `(context-read "sources" "chat_agent.hy" 1 30)` or `(context-read "test_error" "" 20 10)`. Reads start at line 1 or later and return up to 80 lines. An invalid request gets one correction per run in the same stage. Only a successful excerpt uses the read allowance. The excerpt extends the view already selected for the call, including any compacted fields.

The default cost check starts at **16,000 estimated input plus reserved output tokens**. Articoder sends the model a small field profile. The model must return `(confirm "exact-view-hash")`, `(compact ["sources"])` or `(cancel)`. Only a matching confirmation or a sufficiently smaller view can proceed. The operator can set `--confirm-tokens` and `--context-tokens` on the project runner. The default hard limits are 32,768 projected tokens and 96 KiB of rendered input. Normal calls reserve 4,096 output tokens and the cost check reserves 256. The API adapter enforces output limits. Subscription reservations are planning estimates.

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

### Topics, direct messages and notifications

Add `--mail-review` to send a CI-verified milestone for review, or point the harness at a saved report. The default backend uses the signed-in ChatGPT subscription. Use `--fixture` for an offline rehearsal.

```sh
hy project_agent.hy --review-run .articoder-runs/first/report.json --out .articoder-runs/first-review
```

[OWNERS.arti](OWNERS.arti) is a Lisp table read from the proposal’s base revision. For each changed path, the first matching row names one or more reviewers. A final `_` supplies the default. Paths are exact and repository-relative. A rename consults both paths.

```lisp
(((path "coder.arti")    "runtime@progp.test")
 ((path "mail_store.hy") "mail@progp.test")
 (_                      "reviewer@progp.test"))
```

The coder posts **one** `(review-request …)` to the review topic. Each owner and each matching subscriber receives one notice, even when several rules or subscriptions select the same agent. The harness runs one private reply per owner, with their paths in the evidence, and one coder acknowledgement per reply. Other subscribers can consume their queued notice on a later turn. By default, the host admits the owners selected by the pinned rules to the review board. Use `--strict-review-members` to require existing membership, or `--review-member ADDRESS` to grant membership explicitly. Ownership routes review and leaves merge authority with the project.

For example, a review of `coder.arti` could produce these three model outputs. IDs and hashes are illustrative.

```lisp
(send! (topic "patches@progp.test" review)
       '(review-request (change (base "b21c6c5") (patch "2d46…"))
                        "Does the test cover an already-correct revision?"))
(send! "coder@progp.test" '(review "Add a case that expects zero backend calls." 9)
       :in-reply-to 2)
(acknowledge 3 9 "Exercise the guard with an already-correct revision.")
```

Each turn declares its interface in Hy. For example, `(reply 2 "runtime@progp.test")` pins the sender, destination and parent message. The model receives one Lisp expression containing the allowed reply form, notices and evidence. It supplies the review sentence and score. The host validates the form before delivery.

```hy
(defturn reply [request-id [actor reviewer-address]] actor
  "Answer the topic notice privately. Use the patch and guidelines to give one specific sentence and a score."
  `(send! ~coder-address '(review (text sentence) (integer score 1 10)) :in-reply-to ~request-id)
  deliver!)
```

SQLite stores the board under `articoder-boards/` in the repository’s common Git directory, with a separate database per backend. Linked worktrees share it. Repeating a review of the same artifact resumes its first unfinished turn, including from a different output directory. An interrupted model call can repeat inference. A completed send appears once. Revisions predating `OWNERS.arti` retain their original single reviewer and per-run `mail.sqlite3`; resume those reviews in the original output directory.

In Desktop, `(inspect board)` reads the five newest public posts. To read forward, use `(eval (read-since (topic "patches@progp.test" review) 0))`, then pass the returned cursor for the next page. Desktop reads the board for the current repository and backend as `articoder@progp.test`. An ordinary owner-routed review admits that reader. On a membership-restricted board, the host can grant `--review-member articoder@progp.test`. Direct replies stay in the participants’ mailboxes.

The operator transcript, `mail-review.json`, records the owner-to-path mapping, public request, exact turn inputs, private exchanges and usage for the reviewed artifact. Only topic posts appear in its `board` list. The [abstract example](abstract/README.md#a-goal-arrives-by-mail) shows how a notice can feed a goal to `prog`. Git export of shared boards remains a proposal inspired by [lore’s archives](https://www.kernel.org/lore.html).

### Operator mail in the Codex terminal

Start the terminal adapter with a sandbox inspection as its first turn. The optional mail directory keeps the conversation and exported receipts across launches.

```sh
.venv/bin/python codex_tui_fixture.py --mail-dir .articoder-runs/operator --goal '(sandbox inspect)'
```

Enter these forms directly in the terminal. They run locally without a model call.

```lisp
(sandbox inspect)
(sandbox (test clamp (min upper (max lower value))))
(review-request (revision "7215786") (expect (backend-calls (repair already-correct)) 0))
```

Inspection reads the project README and attempts to create a private scratch file under the worker’s Codex profile. Its reply reports the two observations and the configured network setting. The test form runs the supplied expression against the six clamp examples in a fresh sandboxed interpreter and returns the counts.

The review form opens the CLI’s native question dialog. The renderer supplies the English question and choices for this claim. The operator sends back `(review covered)`, `(review missing-test)`, or `(review unsure)`. The adapter uses Articoder’s direct-mail store for requests and replies. Each `notice` includes the sender, message ID and parent ID. Worker results come from `sandbox@progp.test`. Human verdicts come from `operator@progp.test`.

To export a verdict with message ID 6, enter `(save-review! 6)`, substituting the ID from your own review. The terminal requests write permission for the exact destination `review-6.sexp`. On approval, a new worker creates that file exclusively. Denial returns a Lisp notice. Grants apply to this one operation. The worker uses `codex sandbox --include-managed-config` with read access and networking disabled. Its export profile adds write access to that one path. The adapter itself needs ordinary write access to its mail directory.

### Inspect model activity

The project harness writes `activity.sqlite3` in its output directory. The serial, parallel and researcher commands print the path to their own run journal. Fixtures use the same format and carry the `fixture` backend label.

```sh
hy audit.hy .articoder-runs/first-review/activity.sqlite3
hy audit.hy .articoder-runs/first-review/activity.sqlite3 --id CALL_ID
```

The first command lists attempts in order. The second shows the exact harness input, backend, actor, stage, model settings, UTC times, elapsed time, reply or error, reported token usage and public protocol events. Each attempt is committed to SQLite before inference starts. A retry gets a new ID. A hard stop can leave a call marked `started` with its final outcome unknown.

The recording rules and inspector live in [audit.hy](audit.hy). A project agent can inspect that file, propose an edit, and run the [audit tests](test_activity.hy) through CI. In Hy, `inspect-call` opens an existing journal read-only and returns the call and its ordered events. The earlier `python activity.py` command also works.

During planning, the model can spend its optional inspection turn on `(inspect-activity)`. Its next prompt receives up to eight of the current run's most recent project-coder calls in chronological order. Each row contains the call ID, stage, status and decision.

```hy
(import audit [inspect-call])
(get (inspect-call ".articoder-runs/first-review/activity.sqlite3" call-id) "events")
```

The summary shows input and output token counts and the cached portion of input. A dash means the provider omitted the count. The detailed record preserves the usage breakdown it supplied, including reasoning-token counts when available. Counts can include provider context beyond the visible Articoder prompt. Message text and aggregate counts are the finest level of detail this journal captures.

A mail turn’s receipt links its winning call through `activity_id`. Rejected replies keep their text and validation error. Concurrent proposals that lose the commit race are marked `superseded`. For a project milestone, `parsed` means the reader accepted the Lisp syntax. The run report records the subsequent CI and publication decisions.

The journal is local operator data and includes private notices and source code sent as evidence. New journal files are readable and writable by their owner. The adapters record Articoder’s instructions, public assistant output and provider event metadata. Credentials, HTTP authorization headers and hidden reasoning are outside the capture. Codex event timestamps reflect when the adapter reads the CLI output. Earlier runs retain the transcripts and receipts they originally saved.

### Further language sketches

**A continuously self-programming system** runs three loops concurrently. One acts in the world and calls for help when a skill is missing or fails. The second improves the skills. The third improves the developer that writes them.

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

Run the offline suspend/repair/resume benchmark from this directory.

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
