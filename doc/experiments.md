# Compare program and coder revisions

Run these experiments from the repository root. The measurements below come from recorded runs. Use the fixtures to exercise selection offline.

## Optimizing a stored program

In the multilingual sort experiment, `optimize` is an ordinary Lisp program built from the existing [develop](../develop.arti) and [discover](../discover.arti) forms. The experiment supplies the editor, the checks and the scoring functions. The caller supplies a flat list of entries such as `[["fr" "quatre-vingts"] ["en" "eighty"] ["decimal" "80"]]`. The recorded harness groups three entries into each decoding job.

```lisp
(defprog optimize [program]
  (let [candidate (develop program
                           (fn [revision] (check-improvement program revision))
                           (fn [revision reason] (propose-child program revision reason))
                           3)
        result (discover program [candidate] trial fresh)]
    (nth 0 result)))
```

`develop` starts with the original revision. On 20 trial jobs, `check-improvement` checks the numeric keys, original spellings, multiplicities and order of ties. A candidate must also delegate fewer decoding jobs than its parent. When the check asks for another edit, `propose-child` receives the current source and the reason, and stores a checked child revision. The final `3` gives the loop up to three edits.

`discover` compares the challenger with the original on 31 fresh jobs. An exact tie keeps the original. `(nth 0 result)` returns the winning revision, which the caller can invoke immediately or reload later.

The model proposed calling the host’s `parse-integer` with the language tag and spelling of each row. The selected proposal needed one closing parenthesis before testing. On the fresh jobs the original delegated 31 decoding jobs and the child delegated zero. Reloaded from the program store, the child preserved the stable ordering of all 3,000 entries.

## What if a number is misspelled?

Change `eighty` to `eigthy` in the 3,000-entry sort. The optimized revision stops at the English parser. Luna Flex reads the same batch as `(defprog keys [] [484 602 80])`. Using that 80 as the sort key puts `eigthy` in its intended place and preserves the spelling the caller supplied.

We changed one entry per run. The worker saw the original prompt and three entries, with no hint about the edit or the intended value. We made one fresh request for each changed batch and replayed the other 999 worker answers. The check compared all 3,000 keys and original input spellings in stable order against the pre-edit numeric values.

| Single change | Intended key | Optimized parser | Luna’s first answer |
| --- | ---: | --- | ---: |
| Clean control, `eighty` | 80 | 80 | 80 (recorded) |
| English `eighty` → `eigthy` | 80 | Rejected | 80 |
| French `quatre-vingts` → `quatre-vignts` | 80 | Rejected | 80 |
| Decimal `80` → `8O` (letter O) | 80 | Rejected | 80 |
| French `quatre-vingts` → `quatre-vingt` | 80 | Rejected | 80 |
| English `eight` → `eighty` | 8 | 80 | 80 |

We also tried a hand-written Articoder fallback. `parse-batch` returns the keyed rows if all three entries parse locally. On a rejection, `read-batch` supplies the worker’s answer for that batch.

```lisp
(defprog decode-or-defer [job]
  (let [local (parse-batch job)]
    (if local local (read-batch job))))
```

The fallback reproduced the full intended ordering for each of the four rejected spellings, using one worker answer per run. The clean run used none. The fallback replayed the same replies so the comparison tests the routing decision. Across the five fresh Luna Flex requests, usage was 8,213 input tokens (6,456 cache reads) and 75 output tokens.

**What should the optimizer select?** We ran `discover` on those results, requiring an exact sort before comparing worker counts. On clean input both strategies tied at zero calls, so the local parser kept its place. With the English transposition as a trial and the French and decimal errors as held-out checks, the fallback won.

When the held-out check required recovering `eight` from `eighty`, neither strategy qualified. Both read a valid English 80. This particular dataset has one entry per number per language, so a count revealed a missing English 8 and two English 80s. That flags the corruption. Choosing which of the two identical spellings to correct would require more evidence.

## Fork, evaluate and select

**A massively parallel coding harness** runs that same coder on independent forks and selects the result that best meets the goal.

```lisp
(defprog search [program goal n worker judge]
  (best (pmap (fn [branch] (worker branch goal))
              (fork program n))
        judge))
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

## A coder edits its own definition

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

## A researcher revises the coder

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
