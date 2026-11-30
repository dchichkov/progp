# ARC-AGI-3 public practice experiment

This is a bounded exploration baseline, not a claim of five solves. It uses only public SDK observations and advertised actions. The policy tries non-coordinate actions and representative cells of visible color components, prioritizing rarer colors. On revisiting the same visible state it tries the least-used action there, with remaining grid cells available after the component representatives. It does not assume that identical visible frames imply identical hidden state. No environment source is needed or inspected.

For `vc33`, the first two levels also get a bounded branch search. It probes the visible control bands and marker neighborhoods, favoring boards where the marker columns are closer. It ignores the top budget meter when comparing boards, so a meter-only change does not create a new branch. To revisit a board it resets and replays the observed prefix, counting every replayed action against the same step cap. Alignment is a search heuristic; only the SDK's level counter confirms a clear.

## Run and replay

Install `arc-agi==0.9.10` and point `CACHE` at your official offline cache for the five [public demos](https://arcprize.org/tasks?v=3). The default is the `arc_practice_environments` directory under Python's `sysconfig.get_path('purelib')`. The runner never downloads environments.

```sh
python -m pip install arc-agi==0.9.10
python arc_practice.py --game all --max-steps 32 --environments-dir "$CACHE" > practice.json
python arc_practice.py --replay practice.json --environments-dir "$CACHE" > replayed.json
hy -m unittest test_arc_practice_acceptance
```

Use `--game vc33` (or another short ID) to explore or replay just one game. Exit 0 means every selected game reached SDK `WIN`; exit 1 means a report was emitted but at least one game did not win; exit 2 denotes an input or setup error. The acceptance test independently opens the real SDK environments from the default cache and replays the events rather than invoking the CLI replay code.

The JSON records the SDK version and each raw environment ID, completed/total levels, last SDK state, number of `step` calls, and ordered reset and step events with payloads. Resets do not consume the step budget. Replay checks the outcome against the original log. The exploration report also records the number of steps with a visible grid change and compact grid summaries (dimensions, color histogram, and digest) at reset, level transitions, and the end. A digest change with the same histogram shows rearrangement rather than a change in color counts; neither demonstrates level progress by itself.

## Recorded starting point and next milestone

The measurements below are from the preceding best-first candidate, not from this CLI. Exact fresh results for this policy are in the generated report and should be checked by independent replay; they are not inferred from the historical numbers.

| Raw environment ID | Levels | SDK step calls | Final SDK state |
| --- | ---: | ---: | --- |
| `ar25-0c556536` | 0/8 | ~6000 | `NOT_FINISHED` |
| `bp35-0a0ad940` | 0/9 | ~6000 | `NOT_FINISHED` |
| `ft09-0d8bbf25` | 0/6 | ~6000 | `NOT_FINISHED` |
| `ls20-9607627b` | 0/7 | ~6000 | `NOT_FINISHED` |
| `vc33-5430563c` | 1/7 | 6000 | `NOT_FINISHED` |

The earlier search spent thousands of calls without clearing the first level in four games. In `vc33` it cleared the first level but did not reach a second clear. For fresh attempts, a low visible-change count calls for testing more coordinate choices or other advertised actions; many visible changes without a level increment call for inspecting action sequences rather than treating novelty as success. Compare the replayed prefix before and after the first level transition on `vc33` when a fresh run reproduces it. These are diagnostic leads, not inferred game rules. The follow-up milestone is to develop original, observation-driven policies, retain independently verified wins as policies change, and finish only when fresh independent SDK replays reach `WIN` on all five demos.
