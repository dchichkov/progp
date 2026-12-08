# Articoder plays ARC-AGI-3

Articoder evolves itself into a specialized ARC-AGI-3 harness. The checked harness combines Python-backed frame operations, Lisp and `prog` for decision-making, and other Articoder instances for delegated work. `arc-play.arti` runs the current harness on each public SDK observation and carries its episode memory forward. `arc-evolve.arti` asks Articoder to revise the harness, compares the resulting program on fresh training episodes, and promotes verified improvements through the Articoder revision store. `arc_sdk.py` translates public observations and actions from the official environments. [ARC Prize public games](https://arcprize.org/tasks?v=3) · [Official SDK](https://docs.arcprize.org/)

| Split | Public environments | Seeds |
| --- | --- | --- |
| Training | `ar25`, `bp35`, `ft09`, `ls20`, `vc33` | `0` for search and `1` for confirmation |
| Held-out validation | `dc22`, `tr87` | `2` by default |

[Measured training, engine timing and held-out results](arc-agi-3-efficiency.md).

The CLI runs up to five independent games concurrently when workers are enabled. Set `--game-jobs 1` for sequential play. Each game keeps its own SDK session, memory and paired worker replies. Workers across games share the round allowance and can wait for pending model calls to release reservations. Trial receipts are written in suite order.

The training Articoder gets its current harness, public training observations, and recent training results. Recent challenger feedback can include the original template edit, exact subtree replacements against the current incumbent, or the stored source. Longer secondary sources may be shown as labeled excerpts. After an inspection, the next prompt includes detailed baseline frames and worker code for the inspected game and outcomes for all five games. The inspected challenger retains its detailed feedback. Other listed revisions show trial scores and errors. `(inspect-training "full-listed-revision-ID")` retrieves that challenger’s available edits, source and trial details without running an SDK episode. The learner can inspect any recorded training task. Runtime diagnostics help it repair its own code. Its assignment tells it that an independent evaluator will run saved revisions on held-out games. The trainer gives it feedback from training only.

During training, `(inspect-training "incumbent" "ar25" 0 [0 1])` replays the recorded episode and returns the initial public observation and the observation after the first move. A request can select up to four observations. Append a checked program such as `(defprog levels [samples] (map (fn [s] (get (get s "view") "levels")) samples))` before the closing parenthesis to summarize up to 32 selected observations in one request. The program receives the full public grids and returns a small plain-data result. Each selected observation must reproduce its recorded frame hash.

To debug a stateful choice, select `(decisions [14 30 31])` and append a checked measurement. Each sample contains the numbered move (starting at 1), the public view immediately before the move, and the harness’s `memory_before` and `memory_after`. For example, `(defprog stages [samples] (map (fn [s] [(get s "move") (lookup (get s "memory_before") "route-stage" None)]) samples))` reads a route planner’s saved stage. The harness runs from the initial frame with its recorded worker replies, checks the moves and frame hashes through the last requested decision, and independently verifies that prefix. The inspection receipt counts the SDK resets and steps for these replays. It uses zero new model calls.

Use `(decisions [31 32] ["align" "direct" "move"])` to inspect values the policy actually computed. The sample’s `bindings` map contains one entry per requested outer let name. Small plain values are available under `value`. Larger vectors, maps and strings report their type and length, and functions report their type. A replay that reads binding values also checks the original per-move fuel where recorded.

After two consecutive successful diagnostic requests, a large incumbent with an outer `let` can appear as an index of its bindings. Use `(inspect-training "incumbent" ["move" "fallback"])` to read the exact expressions for named bindings, or `(inspect-training "incumbent")` for the complete source. A request can select any number of listed bindings. Unknown names are reported alongside the available matches. Both queries use zero SDK and worker calls. The initial proposal and repairs following a rejected candidate receive the complete policy.

A training probe can mix fixed paths and checked programs. Supply `(rollout max-moves (defprog driver [view memory] ...))` as a single path or as part of a vector of paths. It chooses each hypothetical action from the current public frame. The driver starts with empty memory, returns `[move new-memory]` or `None` and gets 65,536 instructions per decision. Its declared move count shares the same request allowance as fixed paths.

A training probe returns a `from` pair for each unfinished branch below the episode move limit. Supply that pair in place of the recorded action number to continue a hypothetical path. Each continuation opens a fresh SDK session, checks every prior frame hash and then tries the new moves. The incumbent can resume earlier policies’ public practice paths for the same game version, seed and starting frame. Challengers can resume their own paths. Each request shares the usual probe allowance among its new paths.

Training notes include the matching positions saved by that experiment. Use `(inspect-training "incumbent" "ar25" 0 "positions")` to recall the six most recent sets for that task. Each set gives a proposal number and pairs of branch number and path length. For example, if proposal 410 lists `[3,33]`, use `[410 3]` to resume at move 33.

Two runs can reach the same level on different moves. When the experiment reproduces the public frame at the incumbent’s last level gain, `after_incumbent_clear` aligns the two paths there and identifies their first differing decision on that level. Each path has its own move numbers.

During a sequence of experiments, source lookups preserve the binding index. If an analysis fails, the next request includes the error and submitted analysis so the trainer can repair it. A rejected policy edit still restores the complete incumbent source.

When an experiment reaches a level beyond the deployed policy, training evidence reports the level, move number and source proposal. The trainer independently replays the shortest discovered path to each level and checks every public frame hash. This includes terminal moves and progress observed before a training analysis failed. It also recovers discoveries from older saved branches. Reports count this verification separately under `probe_progress_sdk_calls`.

Each discovery includes an executable `inspect` form for the first divergent decision and the level transition. For example, `(inspect-training "incumbent" "ar25" 0 (clear 3 [32 33 100 101]))` returns four observations on a verified path to the third clear. The `move` field identifies the action that produced each view. The `next_move` field identifies the action taken from it, with `None` at the end. An optional measurement program can compare their grids. Use `(probe-training "incumbent" "ar25" 0 (clear 3 100) [[[1]] [[2]]])` to test two choices from the same position. A discovery contributes to a deployed score only when the policy reproduces it in the usual evaluation.

Use `(inspect-training 508)` to read the source and recorded error for a previous practice inspection or probe. At the start of a round, each task can identify a recent failed experiment by proposal number. Source retrieval uses zero SDK calls.

If a completed measurement passes the plain-data memory check but exceeds the 12,288-byte prompt allowance, its receipt includes `saved_result_bytes` and `source_proposal`. Use `(inspect-training 508 (defprog summary [result] [(len result) (get result 0)]))` to compute a smaller answer from the saved value. This works after a restart, uses the standard one-sample measurement fuel, and makes zero SDK or worker calls. Unfinished probe branches still receive continuation handles.

A training note also saves an inspection or probe that supplied no measurement. A fixed-path probe saves its outcome records, including the branch, move, level and pixel changes. A frame inspection saves the requested observation records in order. Either can be queried using the note’s `source_proposal`.

To read the code behind a decision while inspecting it, append `(bindings ["name" ...])` to a training inspection or probe. For example, `(inspect-training "incumbent" "ar25" 0 [30 31] (bindings ["shape" "align"]))` returns both public observations and both exact incumbent definitions in the next model request. The clause also works after a checked measurement.

Wrapping a measured inspection or probe in `with-training-note` also saves its complete result, including when it fits in the prompt. Later Articoder instances see the source proposal and byte count beside that note. They can retrieve selected evidence using the same checked summary form.

To see what a saved policy does from a verified public position, use `(probe-training "incumbent" "ar25" 0 (clear 3 99) (policy 2))`. The harness starts with empty memory, has up to two live moves, and can use its normal lookahead. It gets zero workers by default. `(policy 2 1)` permits one fresh Articoder worker within the round’s existing token allowance. A move number or a saved branch handle can also identify the starting position. Every SDK reset, including those for lookahead and independent verification, reproduces the recorded prefix first.

To try a change at that position, use `(policy 2 (template-edit pattern replacement))` in the same probe. It applies up to eight checked edits to the selected policy, reports the edited revision and independently verifies the resulting moves. A repeated zero-worker experiment reuses its receipt. A verified edit of the current incumbent returns a `submit` form such as `(submit-training 508)`. Returning that form enters the same immutable child in full practice evaluation and fresh confirmation. It remains usable after a restart while its parent is still the incumbent.

For each newly discovered clear beyond the incumbent, `policy_finishes` checks the incumbent one move from the goal, then two, four, and so on within the probe allowance, stopping at the first failed finish. It reports the policy’s moves alongside the successful path’s moves. The worker-free results survive restarts. The training report counts this work under `policy_restart_sdk_calls`. The normal training, confirmation and held-out scores start from a new game.

Use `(run-starts values)` to find consecutive bands in a row or changes in a sequence of measurements. It returns pairs of zero-based index and value. To compare exact pixels over many observations, pass their grids to `grid-bands`. For example, this measurement reads the same rectangle in every selected observation and shares identical rows across time.

```lisp
(defprog measure [samples]
  (grid-bands (map (fn [s] (get (get s "view") "grid")) samples) 0 0 63 63))
```

The result includes the clipped starting column `x`, hexadecimal `row_patterns`, and one entry in `frames` per grid. Each frame lists `[first_y last_y row_index]` spans using inclusive original row coordinates. The order matches the requested observations. Policies and workers can use the same operations.

For object geometry, `(components grid x y width height)` groups equal-color pixels connected along an edge inside the rectangle. It returns `[color area left top right bottom]` for each region in row-major order of its first pixel. Bounds are inclusive and use coordinates in the original grid. Two disconnected pieces can move while their color’s total area and bounding box stay the same.

An Articoder experiment can choose which branch to extend after observing its siblings. Pass a checked program in place of the fixed paths. Node 0 is the starting position. Each `try-move` returns a node number and its public view. For example, this experiment compares the visible effects of two available actions and repeats the action that changed more pixels.

```lisp
(probe-training "incumbent" "ls20" 0 13
  (defprog compare [root]
    (let [grid (fn [position] (get (get position "view") "grid"))
          changed (fn [position] (len (pixel-changes (grid root) (grid position))))
          a (try-move 0 [1])
          b (try-move 0 [2])
          choose-a (> (changed a) (changed b))
          chosen (if choose-a a b)
          next (try-move (get chosen "node") (if choose-a [1] [2]))]
      [(changed a) (changed b) (changed next)])))
```

Switching to an earlier node replays its path and checks each frame hash. All new moves share the request’s probe allowance. The result includes continuation handles for unfinished leaves below the episode move limit.

Use `(test-workers "incumbent" "ar25" 0 1)` to compare a verified training run with a smaller worker allowance. The alternate run uses the same saved policy, move horizon, game version and starting frame. Exact request hashes and occurrence counts bind each delegated program to its original input. If a changed decision asks for an unrecorded program, the comparison reports the missing reply. Zero-worker comparisons also work with older receipts. The operation uses zero live model calls and reports its SDK work separately under `worker_limit_sdk_calls`.

When the baseline hires workers and the practice color check has a verified original-color control, the trainer also sees `with_workers` beside `original`. Both use the original colors and the same move cutoff. The comparison shows levels, the move at the last clear, and how many hires came afterward. It reuses the baseline trace and the existing control.

The trainer can wrap any proposal, inspection or round ending in `(with-training-note "topic" "finding" action)`. Its next invocation receives the latest learner-authored note for each of the six most recently updated topics. Each note identifies the incumbent at the time it was written. These notes persist in the training store across restarts.

Articoder can repair a previous challenger with `(revise-training "base" (template-edit pattern replacement) ...)`. The base is the complete source of the incumbent or a listed training challenger, identified by `"incumbent"` or the challenger's revision ID. Each edit must match one subtree after the preceding edits. Up to eight edits produce one checked child of the current incumbent, so Articoder can change a definition and its uses together. The child goes through the full training and confirmation comparisons.

Policies, workers and training analyses can read a rectangular patch with `(region grid x y width height)`. It clips to the public grid and returns a flat vector in row-major order. For example, `(count-of (region grid x y 3 3) color)` counts pixels of one color in a local neighborhood. Use `(in-region records x y width height)` to select coordinates or whole pixel-change records in a rectangle. It preserves their order and their original coordinates. Use `(bounds (pixel-changes before after))` to locate the rectangle enclosing all changed pixels. For `inspect-training` and `probe-training` requests, the trainer can supply a single omitted final closing parenthesis, including when the request carries a training note. The journal retains the submitted text and the proposal store records the checked action. A training analysis can return up to 12,288 JSON bytes of plain data within the usual checked data limits.

To compare alternative moves from a recorded training position, use `(probe-training "incumbent" "ar25" 0 10 [[[1]] [[2] [1]]])`. Each path runs in its own SDK session after the same ten recorded moves reproduce their frame hashes. The default result includes the move, state, levels, and a sample of pixel changes at each step. An optional checked program receives the shared starting view followed by each hypothetical step, labeled with its zero-based branch index and one-based step. The training report counts SDK resets, replayed prefix steps, and hypothetical steps. Promotion still requires fresh training and confirmation trials.

To test whether a policy depends on particular display colors, Articoder can request `(test-palette "incumbent" "ar25" 0 [0 2 1 3 4 5 6 7 8 9 10 11 12 13 14 15] 64 0)`. This runs an original and a recolored episode from the same recorded training layout with up to 64 moves and zero workers each. The palette gives the displayed color for each original index. Articoder chooses the move and worker limits within the usual allowances. Both episodes use the public SDK and independent replay. The trainer receives both outcomes and records their SDK costs under `palette_sdk_calls`. These diagnostic episodes draw on the current model allowance and are excluded from promotion scoring.

The harness decides how to split work using `(delegate [[role task evidence] ...])`. A batch can contain up to eight assignments with role names of up to 60 characters and task briefs of up to 4,096 characters. Child Articoder instances work in parallel and return checked programs. When executed, they can delegate further within the same episode allowance. The parent can reuse a worker across moves with `remember-skill` and `skill`, and test candidate moves with `probe` on a fresh replay before choosing an action for the live session. Use `(map-checked callback items)` to run workers or probes over a collection. Episode receipts record worker calls and token use, live moves, and probe overhead.

A revision retains each previously verified training level and win. A verified new win or level clear can justify additional actions, probes, or worker calls. When progress is tied on every game, the revision must improve at least one game's efficiency without reducing another's. The comparison prioritizes live actions, then probe overhead, then worker calls. Probe overhead includes rebuilding the session up to its current move. Independent replay checks every observed frame against a fresh SDK session. Validation reads the deployed revision store and uses fresh instances of the held-out games. Fixed public games can produce identical layouts across seeds.

When these measures tie, the trainer compares checked instructions spent reaching the highest level cleared in each episode. Both trials must have a recorded clear and instruction count for this comparison. A policy that reaches the same level on the same move can earn promotion by making the calculation cheaper. The Python-backed `(bounds coordinates)` operation is available to policies, workers and training analyses. It returns inclusive `[left top right bottom]` bounds or an empty vector for no coordinates.

The harness can call `(try-worker worker view memory)` to receive `None` on a delegated worker's runtime error and choose a fallback. It can check returned data with `map?` and `vector?` before consuming it. The worker's instructions and effects still count against the episode allowances. The harness can check `(fuel-left)` before spending instructions on search. Training receipts include the highest instruction cost among completed moves and the fuel remaining after the last move. The harness can return `None` to end an episode while preserving its verified progress.

For a policy with an outer `let`, a verified training clear also records `fuel.bindings_to_progress`. It lists the five most expensive bindings through the last clear, including checked helpers and workers called while computing each value. The entry `(body)` counts the final expression or expressions of the let. The larger `instructions_to_progress` total also includes the remaining bindings and the episode driver.

The training CLI also measures each incumbent on a pair of worker-free practice episodes. One uses the original colors and one swaps the two most frequent nonzero colors in the initial frame. Ties use the smaller color ID first. The layout, game rules and move limit match. The default limit is the smaller of 128 and the training episode limit. Set `train --color-check-steps 0` to disable these comparisons. The trainer stores both receipts, reuses them for the same policy and layout, and reports new SDK work under `color_check_sdk_calls`. The learner sees the paired results in `practice_color_check`. Official training and confirmation still determine promotion.

The paired color check reports `first_changed_move` when the two worker-free harnesses choose different actions. Use `(inspect-training "incumbent" "ft09" 0 "color-choice")` to see the public views immediately before that choice and the move each harness selected. A checked measurement can compare the two samples using `case`, `view`, `move_number` and `next_move`. The inspection replays the shared action prefix once and verifies both sets of frame hashes.

## Planning on a graph

For a rectangular lattice, `(grid-edges width passable)` constructs outgoing edges from the harness’s row-major vector of passability decisions. Each truthy cell connects to its passable neighbors in up, down, left, right order. Blocked cells have no edges. The final row can be shorter than the others. Both the row width and the number of cells are bounded at 4096.

Use `(distances-to edges goals)` to plan on a graph built by your policy or worker. Each entry of `edges` is the vector of outgoing neighbors of that zero-based node. The result gives the shortest directed distance from each node to any supplied goal, with `-1` for unreachable nodes. For example, `(distances-to [[1] [2] [] []] [2])` returns `[2 1 0 -1]`. In a maze the harness still decides which locations are passable, which transitions are legal and which public features identify a goal.

## Run

Install Hy and the pinned SDK in one environment, and cache the pinned public versions with the official SDK before running offline. `--cache` accepts the SDK cache directory. The default is `arc_practice_environments` in the active Python environment’s `purelib` directory. Training with `--rounds` greater than zero uses the signed-in Codex CLI to propose checked Articoder source.

```sh
python -m pip install hy==1.3.1 arc-agi==0.9.10
python arc_selfplay.py --state .articoder-runs/arc-native-five --cache "$CACHE" train --rounds 0
python arc_selfplay.py --state .articoder-runs/arc-native-five --cache "$CACHE" validate
python arc_selfplay.py --state .articoder-runs/arc-native-five --cache "$CACHE" train --rounds 6
python arc_selfplay.py --state .articoder-runs/arc-native-five --cache "$CACHE" validate
```

Use `validate --revision ID` to replay a saved harness. Repeat `--revision` or `--seed` to compare several revisions or fresh sessions. Start a fresh training store whenever the game split changes. Use the same `--steps`, `--probe-steps`, and `--fuel` values across resumes. Changing `--workers` gives both policies the new allowance for each subsequent training comparison. Match all of those settings when comparing independent validation results. By default, each episode allows 128 live moves, up to 32 worker calls, 16 trial moves, and 8 million checked instructions. One evaluation pass over five training games therefore has up to 40 million checked instructions. Articoder receives diagnostics and rejected trial receipts before retrying within the round's token allowances. The round ends when a harness is promoted, Articoder returns `(finish-round)`, or the host cannot admit another proposal under the allowance.

`--input-tokens` and `--output-tokens` set the shared model allowances per evolution round. Each round starts with 1 million input tokens and 100,000 output tokens by default. Proposals, repairs, and delegated workers across all five training games and their confirmation episodes draw from that round's allowance. The next requested round gets a fresh allowance even if the current round runs out. A validation invocation uses a separate allowance across its selected revisions and seeds. The host reserves estimated usage before dispatch and settles each reservation with the Codex usage receipt. In-flight calls can exceed their estimates. The training report includes a budget entry for each round and shows the last round's budget at the top level.

The policy store contains checked harness lineage, activation receipts, and training trials. Training uses SQLite write-ahead logging so a read-only trace monitor can hold a consistent snapshot while training commits new evidence. Use SQLite’s backup API or its `.backup` command to copy the store during a run. Save validation reports separately as JSON for independent monitoring.

## Read the run reports

Training and validation JSON reports include `model_usage` by actor. `calls` counts model requests admitted to the provider. Reused worker replies consume no new call. Token fields give the provider's reported input, output, and cached input. If a receipt omits a token count, the reservation charged for that side appears under `estimated_input_tokens` or `estimated_output_tokens`. `calls_with_cache_usage` counts calls reporting valid cache data. The trainer sees its current round totals and the reported worker tokens for each baseline game when planning a fresh confirmation.

Each trial's `sdk_calls` counts resets and steps for live play, probe paths and their replayed prefixes, and independent verification. `trial_sdk_calls` sums these across the report or round. Diagnostic training inspections are accounted for separately under `inspection_sdk`.

`policy_effects` counts checked requests such as `step`, `probe` and `delegate`, including requests issued by delegated programs. A single delegation request can dispatch multiple workers. For programs invoked via `try-worker`, the per-worker receipt counts executions, errors and checked instructions, including nested work. It records the most recent return value up to 256 JSON bytes, or the shape of a larger value. Detailed training feedback shows the subsequent live move when one was played. A worker called directly by the policy can execute without a `try_worker` receipt. Training also reports `evolution_effects` for proposals, evaluations and promotions. Divide a round's request count by its `elapsed_seconds` to measure throughput including time spent waiting for models.

## Reproduce engine timings

With the pinned SDK and the five training games cached locally, run:

```sh
python arc_replay_benchmark.py --cache "$CACHE" --repeats 3
```

The benchmark loads a fixed policy from Git history and uses nine recorded worker replies. Each reply is bound to its original request. All five games must reproduce their recorded moves, frame hashes, instruction counts and probe costs, including an independent SDK replay. The run uses zero live model calls. It reports median wall time and process CPU time for the five episodes, including verification. Compilation and SDK initialization occur before timing.

Pass `--engine /path/to/checkout` to run the same workload on another engine revision. A shallow checkout can use `--policy /path/to/arc-policy-trained.arti` with the policy from commit `0879da2`. The benchmark verifies the canonical source hash before running.
