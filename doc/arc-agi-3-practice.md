# Articoder plays ARC-AGI-3

The player and its evolution loop are checked Articoder programs. `arc-play.arti` invokes the active policy on each public SDK observation and carries the policy’s episode memory forward. `arc-evolve.arti` asks Articoder for a child policy, compares that child on fresh training episodes, and promotes a verified improvement through the Articoder revision store. `arc_sdk.py` opens the official environments and translates their public observations and actions. [ARC Prize public games](https://arcprize.org/tasks?v=3) · [Official SDK](https://docs.arcprize.org/)

| Split | Public environments | Seeds |
| --- | --- | --- |
| Training | `ar25`, `bp35`, `vc33` | `0` for search and `1` for confirmation |
| Held-out validation | `ft09`, `ls20` | `2` by default |

The trainer gives the developer its current checked policy, public training observations and recent training results. It retains each previously verified training level and win. A revision improves the score by clearing more levels, reaching `WIN`, or reaching the same progress in fewer actions. Independent replay checks every observed frame against a new SDK session before progress counts. An external validation command reads the deployed revision store and uses fresh instances of the held-out games. The comparison uses actual levels, wins and SDK steps. Fixed public games can produce identical layouts across seeds.

## Run

Install Hy and the pinned SDK in one environment, and cache the pinned public versions with the official SDK before running offline. `--cache` accepts the SDK cache directory. The default is `arc_practice_environments` in the active Python environment’s `purelib` directory. Training with `--rounds` greater than zero uses the signed-in Codex CLI to propose checked Articoder source.

```sh
python -m pip install hy==1.3.1 arc-agi==0.9.10
python arc_selfplay.py --state .articoder-runs/arc-native --cache "$CACHE" train --rounds 0
python arc_selfplay.py --state .articoder-runs/arc-native --cache "$CACHE" validate
python arc_selfplay.py --state .articoder-runs/arc-native --cache "$CACHE" train --rounds 6
python arc_selfplay.py --state .articoder-runs/arc-native --cache "$CACHE" validate
```

Use `validate --revision ID` to compare a previous deployed policy with the active one. Repeat `--revision` or `--seed` to compare several revisions or fresh sessions. Use the same `--steps` value for a training store across resumes and for comparable validation results. The store contains checked policy lineage, activation receipts and training trials. Save validation reports separately as JSON for independent monitoring.
