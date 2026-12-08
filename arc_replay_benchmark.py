"""Time a fixed five-game ARC training replay against a local Articoder checkout."""

import argparse
from contextlib import closing, redirect_stdout
from hashlib import sha256
import json
import logging
from pathlib import Path
from statistics import median
import subprocess
import sys
from time import perf_counter, process_time


ROOT = Path(__file__).resolve().parent
FIXTURE = ROOT / "fixtures" / "arc-training-replay.json"


def digest(value):
    encoded = json.dumps(value, sort_keys=True, separators=(",", ":")).encode()
    return sha256(encoded).hexdigest()


def replay_game(player_type, worlds, policy, settings, game):
    workers = iter(game["workers"])
    mismatches = []

    def work(view, role, task, evidence):
        reply = next(workers, None)
        if reply is None or reply["request"] != digest([view, role, task, evidence]):
            mismatches.append(role)
            return {"error": "Worker request differs from the recorded request."}
        return {key: reply[key] for key in ("source", "error") if key in reply}

    player = player_type(worlds, settings["steps"], work, settings["workers"],
                         settings["probe_steps"], settings["fuel"])
    start_wall, start_cpu = perf_counter(), process_time()
    trial = player.trial(policy, tuple(game["task"]))
    wall, cpu = perf_counter() - start_wall, process_time() - start_cpu
    if mismatches or next(workers, None) is not None:
        raise ValueError(f"Worker requests diverged for {game['game_id']}.")
    if not trial["verified"] or trial["error"]:
        raise ValueError(f"Independent SDK replay failed for {game['game_id']}: {trial['error']}")
    for field in ("initial", "game_id", "quality", "steps", "probe_sdk_calls"):
        if trial[field] != game[field]:
            raise ValueError(f"{field} differs for {game['game_id']}.")
    if digest(trial["trace"]) != game["trace_sha256"]:
        raise ValueError(f"Moves, frame hashes or checked instructions differ for {game['game_id']}.")
    return {"task": game["task"], "levels": trial["levels"], "steps": trial["steps"],
            "probe_sdk_calls": trial["probe_sdk_calls"], "worker_replies": len(game["workers"]),
            "wall_seconds": wall, "cpu_seconds": cpu}


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("--engine", type=Path, default=ROOT, help="checkout containing arc_selfplay.py")
    parser.add_argument("--cache", type=Path, help="official offline ARC SDK cache directory")
    parser.add_argument("--policy", type=Path, help="local copy of the fixture's pinned policy")
    parser.add_argument("--repeats", type=int, default=3)
    args = parser.parse_args()
    if args.repeats < 1:
        parser.error("--repeats must be positive")
    engine = args.engine.resolve()
    if not (engine / "arc_selfplay.py").is_file():
        parser.error("--engine must contain arc_selfplay.py")
    sys.path.insert(0, str(engine))
    from arc_selfplay import DEFAULT_CACHE, SDKWorlds, Space, Player, open_store, policy_capabilities

    settings = json.loads(FIXTURE.read_text())
    if args.policy:
        source = args.policy.read_text()
    else:
        blob = settings["policy_commit"] + ":" + settings["policy_file"]
        try:
            source = subprocess.check_output(["git", "cat-file", "blob", blob], cwd=ROOT, text=True)
        except (OSError, subprocess.CalledProcessError) as error:
            raise ValueError(f"Cannot read {blob}. Pass its saved source with --policy.") from error
    with closing(open_store(":memory:")) as db:
        policy = Space(db, policy_capabilities()).commit(source)
    if sha256(policy.source.encode()).hexdigest() != settings["canonical_source_sha256"]:
        raise ValueError("The checked policy source differs from the benchmark fixture.")

    logging.disable(logging.INFO)
    runs = []
    with redirect_stdout(sys.stderr):
        worlds = SDKWorlds(args.cache or DEFAULT_CACHE)
        for _ in range(args.repeats):
            games = [replay_game(Player, worlds, policy, settings, game) for game in settings["games"]]
            runs.append({"games": games, "wall_seconds": sum(g["wall_seconds"] for g in games),
                         "cpu_seconds": sum(g["cpu_seconds"] for g in games)})
    print(json.dumps({"policy_revision": settings["revision"], "engine": str(engine), "model_calls": 0,
                      "median_wall_seconds": median(r["wall_seconds"] for r in runs),
                      "median_cpu_seconds": median(r["cpu_seconds"] for r in runs), "runs": runs}, indent=2))


if __name__ == "__main__":
    try:
        main()
    except (ValueError, OSError, RuntimeError) as error:
        sys.exit(str(error))
