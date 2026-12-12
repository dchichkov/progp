"""Run the trained ARC policy in a checked Python REPL, or compare both source languages."""

import argparse
from concurrent.futures import ThreadPoolExecutor
from contextlib import closing, redirect_stdout
from hashlib import sha256
import json
import logging
from pathlib import Path
from statistics import median
import sys
from time import perf_counter, process_time

from arc_selfplay import (DEFAULT_CACHE, ROOT, SDKWorlds, Player, Space,
                          VALIDATION, fingerprint, open_store, policy_capabilities, program_form,
                          recorded_worker_replies)
from prog_eval import read_prog
from .__main__ import Console
from .session import Session
from .syntax import python_source

FIXTURE = ROOT / "fixtures" / "arc-python-parity.json"


def worker_draw(game, language):
    receipt = game
    if language == "python":
        workers = []
        for original in game["workers"]:
            worker = original.copy()
            if "source" in worker:
                try:
                    worker["source"] = python_source(read_prog(worker["source"]))
                except ValueError:
                    # The recorded reader rejected this reply before the worker could run.
                    if "error" not in worker:
                        raise
                    del worker["source"]
            workers.append(worker)
        receipt = {"workers": workers}
    return recorded_worker_replies(receipt)


def frozen_trial(worlds, revision, language, settings, game):
    task = tuple(game["task"])
    limit = settings["validation_steps"] if task[0] in VALIDATION else settings["steps"]
    player = Player(worlds, limit, worker_limit=settings["workers"], probe_limit=settings["probe_steps"],
                    fuel=settings["fuel"], language=language)
    replies = worker_draw(game, language)
    wall, cpu = perf_counter(), process_time()
    trial = player.trial(revision, task, replies, replay_only=True)
    wall, cpu = perf_counter() - wall, process_time() - cpu
    if trial["error"] or not trial["verified"]:
        raise ValueError(f"Independent replay failed for {task}: {trial['error']}")
    for field in ("initial", "game_id", "total", "quality", "steps", "probe_sdk_calls"):
        if trial[field] != game[field]:
            raise ValueError(f"{field} differs from the recorded {task} episode")
    if fingerprint(trial["trace"]) != game["trace_sha256"]:
        raise ValueError(f"Moves, frames or instruction counts differ for {task}")
    slots = [(w["request_sha256"], w["request_index"]) for w in trial["workers"]]
    if slots != list(replies):
        raise ValueError(f"Worker dispatch differs for {task}")
    return {"task": list(task), "levels": trial["levels"], "total": trial["total"],
            "win": bool(trial["quality"][0]), "steps": trial["steps"], "workers": len(slots),
            "probe_sdk_calls": trial["probe_sdk_calls"], "trace_sha256": game["trace_sha256"],
            "verified": True, "wall_seconds": wall, "cpu_seconds": cpu}


def compare(cache, repeats):
    if repeats < 1:
        raise ValueError("repeats must be positive")
    settings = json.loads(FIXTURE.read_text())
    policies = {}
    for language in ("lisp", "python"):
        with closing(open_store(":memory:")) as db:
            space = Space(db, policy_capabilities(language))
            revision = space.commit(program_form("arc-policy-trained", language))
        if sha256(revision.source.encode()).hexdigest() != settings["canonical_source_sha256"]:
            raise ValueError(f"{language} policy differs from archived revision {settings['revision']}")
        policies[language] = revision
    runs = {key: [] for key in policies}
    for i in range(repeats):
        for language in (list(policies) if i % 2 == 0 else list(reversed(policies))):
            worlds = SDKWorlds(cache)
            games = [frozen_trial(worlds, policies[language], language, settings, game)
                     for game in settings["games"]]
            runs[language].append({"games": games, "cpu_seconds": sum(g["cpu_seconds"] for g in games),
                                   "wall_seconds": sum(g["wall_seconds"] for g in games)})
    return {"archived_revision": settings["revision"], "model_calls": 0, "runs": runs,
            "median_cpu_seconds": {key: median(r["cpu_seconds"] for r in rows) for key, rows in runs.items()}}


def repl(cache, path):
    settings = json.loads(FIXTURE.read_text())
    games = {g["task"][0]: g for g in settings["games"]}
    caps = policy_capabilities("python")
    with closing(open_store(path)) as db, ThreadPoolExecutor(max_workers=1) as executor:
        space = Space(db, caps)
        trained = space.commit(program_form("arc-policy-trained", "python"))
        seed = space.commit(program_form("arc-policy", "python"))

        def play(revision, game, seed=0, moves=128):
            if game not in games or type(seed) is not int or type(moves) is not int or not 1 <= moves <= 3000:
                raise ValueError("Choose a public game, integer seed and 1 to 3000 moves")
            # Pin using only gameplay capabilities. Run a fresh episode with its own VM fuel.
            policy = space.load(revision.id)
            def episode():
                player = Player(SDKWorlds(cache), moves, probe_limit=16, language="python")
                trial = player.trial(policy, (game, seed))
                return {k: trial[k] for k in ("task", "levels", "total", "steps", "verified", "state", "error")}
            return executor.submit(episode).result()

        def replay(game):
            return executor.submit(lambda: frozen_trial(SDKWorlds(cache), trained, "python",
                                                       settings, games[game])).result()

        session = Session(db, caps | {"trained": trained, "seed_policy": seed, "play": play,
                                     "replay": replay, "games": list(games)})
        Console(session).interact("Try replay('ft09'), play(trained, 'dc22', 2), or source(seed_policy).")


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("--cache", type=Path, default=DEFAULT_CACHE)
    commands = parser.add_subparsers(dest="command", required=True)
    bench = commands.add_parser("compare")
    bench.add_argument("--repeats", type=int, default=1)
    console = commands.add_parser("repl")
    console.add_argument("--store", default=":memory:")
    args = parser.parse_args()
    logging.disable(logging.INFO)
    if args.command == "repl":
        repl(args.cache, args.store)
    else:
        with redirect_stdout(sys.stderr):
            report = compare(args.cache, args.repeats)
        print(json.dumps(report, indent=2))


if __name__ == "__main__":
    main()
