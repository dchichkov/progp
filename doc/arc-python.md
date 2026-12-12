# ARC-AGI-3 in the Python REPL

The published trained policy cleared **13 of 37 practice levels and 0 of 12 held-out levels** through both source languages. It won all six levels of `ft09`. The Python port reproduced every move, frame hash and per-move instruction count across 695 moves in the official offline SDK.

| Split | Game | Python levels | Lisp levels | Moves per run |
| --- | --- | ---: | ---: | ---: |
| Practice confirmation | ar25 | 3/8 | 3/8 | 165 |
| Practice confirmation | bp35 | 1/9 | 1/9 | 41 |
| Practice confirmation | ft09 | 6/6 | 6/6 | 75 |
| Practice confirmation | ls20 | 1/7 | 1/7 | 79 |
| Practice confirmation | vc33 | 2/7 | 2/7 | 85 |
| Held out | dc22 | 0/6 | 0/6 | 122 |
| Held out | tr87 | 0/6 | 0/6 | 128 |

The seven checked Python definitions include the seed and trained policies, episode loop, checked map, comparison and evolution programs. They compile to the same trees as the originals. The existing VM handles fuel, delegation, probes and checkpoints. Programs use Python definitions, local assignments, conditionals, lambdas, indexing and operators. The larger trained policy also uses the checked `let` expression for nested lexical scopes. [Trained Python policy](../pyprogp/arc_programs/arc_policy_trained.py)

## Try it

From this checkout, use a Python environment with `hy==1.3.1`, `arc-agi==0.9.10` and the seven pinned public games cached. Pass `--cache PATH` before the subcommand if using a different cache. [SDK setup](arc-agi-3-practice.md#run)

```sh
python -m pyprogp.arc repl
```

```pycon
>>> replay("ft09")["levels"]
6
>>> play(trained, "dc22", 2, 4)
{'task': ['dc22', 2], 'levels': 0, 'total': 6, 'steps': 4, 'verified': True, 'state': 'NOT_FINISHED', 'error': None}
>>> def first_action(view, memory):
...     return [[view["actions"][0]], memory]
...
>>> play(first_action, "ls20", 0, 4)["steps"]
4
```

`play(policy, game, seed, moves)` runs a fresh worker-free episode. `replay(game)` reproduces the published worker draw. Use `source(trained)`, `source(seed_policy)`, `edit(...)` and `version(...)` to inspect or revise programs. The authoring session accepts `--store PATH` to keep revisions. Gameplay resolves a submitted revision against the ARC capabilities.

## Reproduce the comparison

```sh
python -m pyprogp.arc compare --repeats 3
python -m unittest test_arc_selfplay test_arc_python
```

The baseline is published commit `2bbb65d`, trained revision `dbbbce2c`. The fixture contains worker requests keyed by digest and occurrence, their recorded answers or errors, and the expected trace digests. The original practice confirmation used seed 1 with up to 256 moves. Held-out validation used seed 2 with up to 128. Each run allows 32 workers, 16 probe moves and 8 million checked instructions per episode. Across seven games each interface reproduced 26 worker requests and 1,007 SDK steps for probes and their prefixes. The benchmark checks the deployed policy source digest and independently replays each episode from reset. It makes zero new model calls. [Replay fixture](../fixtures/arc-python-parity.json)

In three runs per interface, alternating execution order, median process CPU time for all seven episodes and their independent replays was **5.96 seconds for Python and 6.04 seconds for Lisp** on the development Mac. Timing starts after policy compilation. Both interfaces use the same VM.

A separate worker-free promotion check started both stores with the seed policy and supplied the published trained policy as the single proposal. Both trainers advanced from 0/37 to 13/37 on fresh practice confirmation, promoted the same child ID, and then scored 0/12 on held-out validation. This measures how the two trainers judge a supplied candidate. Generating new model proposals is a separate experiment.

## Python trainer and worker turns

`arc_selfplay.py --language python` uses Python for live trainer and worker prompts, the returned definitions, and top-level training requests. A trainer can submit a complete `def arc_policy(view, memory)`, an edit such as `template_edit(x + 0, x)`, a diagnostic such as `inspect_training("incumbent", "ar25", 0, [0, 1])`, or `finish_round()`. Delegated workers return `def arc_worker(view, memory)`. The trainer validates each request using the existing store and promotion checks.

```sh
python arc_selfplay.py --language python --state .articoder-runs/arc-python --workers 0 train --rounds 0
python arc_selfplay.py --language python --state .articoder-runs/arc-python --workers 0 train --rounds 1 --max-proposals 3
python arc_selfplay.py --language python --state .articoder-runs/arc-python --workers 0 validate
```

The first command bootstraps a fresh store. The second sends training prompts to the signed-in Codex subscription. `--max-proposals` bounds trainer turns within each round, including diagnostic requests. A store with deployed revisions can be resumed through either language.
