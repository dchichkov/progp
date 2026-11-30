# Articoder plays ARC-AGI-3

The player and its evolution loop are checked Articoder programs. `arc-play.arti` invokes the active policy on each public SDK observation and carries the policy’s episode memory forward. `arc-evolve.arti` asks Articoder for a child policy, compares that child on fresh training episodes, and promotes a verified improvement through the Articoder revision store. `arc_sdk.py` opens the official environments and translates their public observations and actions. [ARC Prize public games](https://arcprize.org/tasks?v=3) · [Official SDK](https://docs.arcprize.org/)

| Split | Public environments | Seeds |
| --- | --- | --- |
| Training | `ar25`, `bp35`, `vc33` | `0` for search and `1` for confirmation |
| Held-out validation | `ft09`, `ls20` | `2` by default |

The trainer gives the developer its current checked policy, public training observations and recent training results. The developer knows its saved policies face held-out evaluation. It receives feedback from training only. Policies can use Python-backed frame operations in checked Lisp, maintain episode memory and call `(consult question memory)` for an isolated Articoder guest. The parent runs the guest’s checked program and chooses the SDK action. Every consultation is recorded in the episode that requested it.

A revision retains each previously verified training level and win. It improves the score by clearing more levels, reaching `WIN`, reaching the same progress in fewer SDK actions, or spending fewer consultations at the same level and action count. Independent replay checks every observed frame against a fresh SDK session. Validation reads the deployed revision store and uses fresh instances of the held-out games. Fixed public games can produce identical layouts across seeds.

## Run

Install Hy and the pinned SDK in one environment, and cache the pinned public versions with the official SDK before running offline. `--cache` accepts the SDK cache directory. The default is `arc_practice_environments` in the active Python environment’s `purelib` directory. Training with `--rounds` greater than zero uses the signed-in Codex CLI to propose checked Articoder source.

```sh
python -m pip install hy==1.3.1 arc-agi==0.9.10
python arc_selfplay.py --state .articoder-runs/arc-native --cache "$CACHE" train --rounds 0
python arc_selfplay.py --state .articoder-runs/arc-native --cache "$CACHE" validate
python arc_selfplay.py --state .articoder-runs/arc-native --cache "$CACHE" train --rounds 6
python arc_selfplay.py --state .articoder-runs/arc-native --cache "$CACHE" validate
```

Use `validate --revision ID` to replay a saved policy. Repeat `--revision` or `--seed` to compare several revisions or fresh sessions. Use the same `--steps` and `--consults` values for a training store across resumes and for comparable validation results. `--consults` defaults to two calls per episode. The store contains checked policy lineage, activation receipts and training trials. Save validation reports separately as JSON for independent monitoring.
