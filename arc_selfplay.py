"""Train checked Articoder players on ARC and evaluate saved revisions separately."""

import argparse
from contextlib import closing, redirect_stdout
from hashlib import sha256
import json
import operator
from pathlib import Path
import sqlite3
import sys

import hy
from arc_sdk import DEFAULT_CACHE, SDKWorlds
from audit import Journal, model_call
from inference import standard
from prog_eval import compile_prog, read_prog
from prog_live import run_requests
from prog_store import Space
from releases import open_store


ROOT = Path(__file__).resolve().parent
TRAIN = ("ar25", "bp35", "vc33")
VALIDATION = ("ft09", "ls20")
ROUTE = "arc-training"
POLICY = "arc-policy"
STORE = "policies.sqlite3"
POLICY_SIGNATURE = ("view", "memory")


def integer_op(operation):
    def calculate(left, right):
        if type(left) is not int or type(right) is not int:
            raise ValueError("Arithmetic takes integer operands")
        if left.bit_length() > 64 or right.bit_length() > 64:
            raise ValueError("Arithmetic operands must fit in 64 bits")
        return operation(left, right)

    return calculate


def bounded_range(*args):
    values = range(*args)
    if len(values) > 4096:
        raise ValueError("A range may contain at most 4096 elements")
    return list(values)


def put(memory, key, value):
    if type(memory) is not dict or type(key) is not str:
        raise ValueError("put requires a memory map and a string key")
    return {**memory, key: value}


def check_grid(grid):
    if len(grid) > 64 or any(len(row) > 64 for row in grid):
        raise ValueError("Frame operations accept grids up to 64 by 64")


def points(grid, color):
    check_grid(grid)
    return [[x, y] for y, row in enumerate(grid) for x, pixel in enumerate(row) if pixel == color]


def pixel_changes(before, after):
    check_grid(before)
    check_grid(after)
    return [
        [x, y, old, new]
        for y, (left, right) in enumerate(zip(before, after))
        for x, (old, new) in enumerate(zip(left, right))
        if old != new
    ]


def capabilities():
    return {
        "get": operator.getitem, "lookup": lambda table, key, default: table.get(key, default),
        "put": put, "len": len, "contains": operator.contains,
        "points": points, "pixel-changes": pixel_changes,
        "range": bounded_range, "map": lambda function, values: [function(x) for x in values],
        "filter": lambda function, values: [x for x in values if function(x)],
        "zip": lambda left, right: list(zip(left, right)), "sort": sorted,
        "min": min, "max": max, "abs": abs, "sum": sum, "all": all, "any": any,
        "+": integer_op(operator.add), "-": integer_op(operator.sub),
        "*": integer_op(operator.mul), "//": integer_op(operator.floordiv),
        "%": integer_op(operator.mod), "=": operator.eq, "!=": operator.ne,
        "<": operator.lt, "<=": operator.le, ">": operator.gt, ">=": operator.ge,
        "not": operator.not_,
    }


def program(name, extra=None, fuel=4096):
    path = ROOT / f"{name}.arti"
    return compile_prog(read_prog(path.read_text()), capabilities() | (extra or {}), fuel=fuel)


def need(name, *args):
    from prog_eval import Need

    return Need(name, *args)


def policy_capabilities():
    return capabilities() | {"consult": lambda question, memory: need("consult", question, memory)}


def fingerprint(view):
    return sha256(json.dumps(view, sort_keys=True, separators=(",", ":")).encode()).hexdigest()


def memory_size(value, budget=32768, depth=16):
    if budget <= 0 or depth < 0:
        raise ValueError("Policy memory exceeds its data allowance")
    kind = type(value)
    if value is None or kind in (bool, int, str):
        charge = len(value) if kind is str else 1
        if (kind is int and value.bit_length() > 128) or charge >= budget:
            raise ValueError("Policy memory exceeds its data allowance")
        return budget - charge - 1
    if kind is dict:
        for key, item in value.items():
            if type(key) is not str:
                raise ValueError("Policy memory maps require string keys")
            budget = memory_size(key, budget - 1, depth - 1)
            budget = memory_size(item, budget, depth - 1)
        return budget - 1
    if kind is list:
        for item in value:
            budget = memory_size(item, budget - 1, depth - 1)
        return budget - 1
    raise ValueError("Policy memory must contain plain data")


def check_decision(decision, view):
    if type(decision) is not list or len(decision) != 2 or type(decision[1]) is not dict:
        raise ValueError("A policy must return [action memory]")
    move, memory = decision
    if type(move) is not list or not move or any(type(value) is not int for value in move):
        raise ValueError("A move must be an integer vector")
    action = move[0]
    if action not in view["actions"] or not 1 <= action <= 7:
        raise ValueError(f"Action {action} is not available")
    if action == 6:
        if len(move) != 3 or not all(0 <= value <= 63 for value in move[1:]):
            raise ValueError("A click requires [6 x y] on the 64 by 64 SDK screen")
    elif len(move) != 1:
        raise ValueError("A simple action requires [id]")
    memory_size(memory)
    return move


def compact_view(view):
    rows = [
        "".join(format(color, "x") for color in row)
        for row in view["grid"]
    ]
    spans = []
    for index, row in enumerate(rows):
        if spans and row == spans[-1][2]:
            spans[-1][1] = index
        else:
            spans.append([index, index, row])
    return {key: view[key] for key in ("state", "levels", "total", "actions")} | {"grid_rows": spans}


def view_delta(before, after):
    changes = pixel_changes(before["grid"], after["grid"])
    return {"changed": len(changes), "sample": changes[:24]}


class Player:
    def __init__(self, worlds, steps, assistant=None, consult_limit=0):
        self.worlds = worlds
        self.steps = steps
        self.assistant = assistant
        self.consult_limit = consult_limit
        self.play = program("arc-play", {"need": need}, fuel=2_000_000)

    def trial(self, revision, task):
        session = self.worlds(task)
        frame = session.reset()
        initial = fingerprint(frame)
        samples = {"initial": compact_view(frame), "early_actions": []}
        trace = []
        progress = {}
        consultations = []

        def policy_view():
            return frame | {"consults_left": self.consult_limit - len(consultations)}

        def consult(question, memory):
            if not self.assistant or len(consultations) >= self.consult_limit:
                return None
            if type(question) is not str or not 1 <= len(question) <= 1500:
                raise ValueError("Consultation requires a short question")
            memory_size(memory)
            receipt = {"step": len(trace), "question": question}
            consultations.append(receipt)
            try:
                result = self.assistant(compact_view(frame), memory, question)
                receipt["usage"] = result.get("usage", {})
                if "error" in result:
                    raise ValueError(result["error"])
                receipt["source"] = result["source"]
                form = read_prog(result["source"])
                if str(form[1]) != "arc-guest" or tuple(map(str, form[2])) != POLICY_SIGNATURE:
                    raise ValueError("Expected (defprog arc-guest [view memory] ...)")
                return compile_prog(form, capabilities())
            except (OSError, RuntimeError, ValueError, TypeError, KeyError, SyntaxError) as error:
                receipt["error"] = str(error)
                return None

        def advance(pending):
            nonlocal frame
            request = pending.request
            if request.name == "consult" and len(request.args) == 2:
                return pending.resume(consult(*request.args))
            if request.name != "step" or len(request.args) != 1:
                raise ValueError(f"Unexpected play effect: {request.name}")
            move = check_decision(request.args[0], frame)
            previous = frame
            frame = session.step(move)
            trace.append({"move": move, "frame": fingerprint(frame)})
            if len(trace) <= 8:
                samples["early_actions"].append({"move": move, **view_delta(previous, frame)})
            level = frame["levels"]
            if level > previous["levels"]:
                progress.setdefault(level, len(trace))
                samples["last_clear"] = compact_view(frame)
            return pending.resume(policy_view())

        error = None
        try:
            run_requests(self.play, [revision, policy_view(), {}, self.steps], advance)
        except (ValueError, TypeError, RuntimeError, IndexError, KeyError, ArithmeticError) as exc:
            error = str(exc)
        samples["final"] = compact_view(frame)
        verified = error is None and self.verify(task, session.game_id, initial, trace)
        levels = max(progress, default=frame["levels"])
        won = frame["state"] == "WIN" and frame["levels"] == frame["total"]
        return {
            "task": list(task), "game_id": session.game_id, "revision": revision.id,
            "state": frame["state"], "levels": levels, "total": frame["total"],
            "steps": len(trace), "progress_steps": progress, "initial": initial, "trace": trace,
            "verified": verified, "error": error, "consultations": consultations,
            "quality": [int(won), levels, -progress.get(levels, 0), -len(consultations) if levels else 0],
            "observations": samples,
        }

    def verify(self, task, game_id, initial, trace):
        session = self.worlds(task)
        frame = session.reset()
        if session.game_id != game_id or fingerprint(frame) != initial:
            return False
        for event in trace:
            if frame["state"] != "NOT_FINISHED" or event["move"][0] not in frame["actions"]:
                return False
            frame = session.step(event["move"])
            if fingerprint(frame) != event["frame"]:
                return False
        return True


class Trainer:
    def __init__(self, db, player, training, confirmation, propose):
        self.db = db
        self.player = player
        self.training = training
        self.confirmation = confirmation
        self.propose = propose
        self.space = Space(db, policy_capabilities())
        self.better = program("arc-better")
        draft = program("arc-propose", {"need": need})
        self.evolve = program("arc-evolve", {"need": need, "better?": self.better, "draft-policy": draft})
        self.trials = 0
        config = json.dumps({"training": training, "confirmation": confirmation, "steps": player.steps,
                             "consults": player.consult_limit})
        self.suite = "arc-train/" + sha256(config.encode()).hexdigest()
        with db:
            db.execute("CREATE TABLE IF NOT EXISTS arc_training (id INTEGER PRIMARY KEY, config TEXT NOT NULL)")
            db.execute("INSERT OR IGNORE INTO arc_training VALUES (1, ?)", (config,))
            if db.execute("SELECT config FROM arc_training WHERE id=1").fetchone() != (config,):
                raise ValueError("Training scenarios or play allowances differ from this policy store")
            db.execute(
                "CREATE TABLE IF NOT EXISTS arc_trials ("
                "id INTEGER PRIMARY KEY, stage TEXT NOT NULL, revision TEXT NOT NULL, receipt TEXT NOT NULL)"
            )
            db.execute(
                "CREATE TABLE IF NOT EXISTS arc_proposals ("
                "id INTEGER PRIMARY KEY, incumbent TEXT NOT NULL, revision TEXT, source TEXT, error TEXT)"
            )

    def evaluate(self, revision, tasks, stage):
        trials = []
        for task in tasks:
            trial = self.player.trial(revision, task)
            with self.db:
                self.db.execute(
                    "INSERT INTO arc_trials(stage,revision,receipt) VALUES (?,?,?)",
                    (stage, revision.id, json.dumps(trial, separators=(",", ":"))),
                )
            self.trials += 1
            trials.append(trial)
        return trials

    def bootstrap(self):
        incumbent = self.space.active(ROUTE, POLICY)
        if incumbent is not None:
            return incumbent
        seed = self.space.commit((ROOT / "arc-policy.arti").read_text())
        self.space.authorize(
            ROUTE, POLICY, self.suite,
            lambda revision: all(row["verified"] for row in self.evaluate(revision, self.confirmation, "bootstrap")),
        )
        self.space.activate(ROUTE, seed, None)
        return seed

    def publish(self, incumbent, challenger, tasks):
        baseline = self.evaluate(incumbent, tasks, "confirmation")
        passed = False

        def approve(revision):
            nonlocal passed
            result = self.evaluate(revision, tasks, "confirmation")
            passed = self.better(result, baseline)
            return passed

        self.space.authorize(ROUTE, POLICY, self.suite, approve)
        try:
            self.space.activate(ROUTE, challenger, incumbent.id)
        except ValueError as error:
            if passed or str(error) != "The authorized evaluator did not pass this revision.":
                raise
            return incumbent
        return challenger

    def effect(self, pending):
        request = pending.request
        if request.name == "evaluate":
            return pending.resume(self.evaluate(*request.args))
        if request.name == "promote":
            return pending.resume(self.publish(*request.args))
        if request.name != "propose":
            raise ValueError(f"Unexpected training effect: {request.name}")
        incumbent, evidence, previous = request.args
        history = {}
        for revision, receipt in self.db.execute(
            "SELECT revision,receipt FROM arc_trials WHERE stage='training' AND revision<>? "
            "ORDER BY id DESC LIMIT 6", (incumbent.id,),
        ):
            trial = json.loads(receipt)
            if revision not in history:
                history[revision] = {"revision": revision, "source": self.space.load(revision).source[:2500],
                                     "trials": []}
            history[revision]["trials"].append({key: trial[key] for key in ("task", "state", "steps", "quality", "error")})
        source = self.propose(incumbent, evidence, list(history.values()), previous)
        candidate = None
        error = "The developer returned no policy"
        if source:
            try:
                form = read_prog(source)
                if str(form[1]) != POLICY or tuple(map(str, form[2])) != POLICY_SIGNATURE:
                    raise ValueError("Expected (defprog arc-policy [view memory] ...)")
                candidate = self.space.commit(form, incumbent)
                error = None
            except (ValueError, TypeError, SyntaxError) as exc:
                error = str(exc)
                print(f"Rejected Articoder policy proposal: {error}", file=sys.stderr)
        with self.db:
            self.db.execute(
                "INSERT INTO arc_proposals(incumbent,revision,source,error) VALUES (?,?,?,?)",
                (incumbent.id, candidate.id if candidate is not None else None, source, error),
            )
        return pending.resume({"revision": candidate, "source": source, "error": error})

    def run(self, rounds):
        incumbent = self.bootstrap()
        active = run_requests(
            self.evolve, [incumbent, self.training, self.confirmation, rounds], self.effect,
        )
        return {
            "initial_revision": incumbent.id, "active_revision": active.id,
            "lineage": self.space.history(active), "trials": self.trials,
            "training_games": sorted({game for game, _ in self.training}),
        }


def live_proposer(path):
    from subscription import subscription_client

    journal = Journal(subscription_client(prompt_limit=None), path, "subscription")

    def propose(incumbent, rows, history, previous):
        evidence = [{
            key: row[key] for key in ("task", "game_id", "state", "levels", "total", "steps", "observations", "error")
        } | {"recent_moves": [event["move"] for event in row["trace"][-24:]],
             "consultations": [{"source": item.get("source", "")[:2500], "error": item.get("error")}
                               for item in row["consultations"][-2:]]} for row in rows]
        prompt = (
            "You are Articoder's ARC policy developer. Evolve your own checked program using the "
            "training evidence below. An independent evaluator will run your saved policies on a held-out "
            "set of ARC-AGI-3 games. Your feedback contains training data only. Develop policies that "
            "transfer to unfamiliar games by adapting to their public observations during play. "
            "Combine efficient Python-backed frame primitives with checked Lisp policy logic and prog/Articoder "
            "instances for AI assistance. AI is available through the Articoder consult capability. Use local "
            "computation for routine moves and spend consultations where they improve decisions. "
            "Return (defprog arc-policy [view memory] ...) as one bare Lisp form. "
            "The policy sees only public view and its own memory; start with an empty map each episode. "
            "Return [[id] new-memory] for simple moves or [[6 x y] new-memory] for a click. "
            "Read view keys state, levels, total, actions, grid, frames, width, height and consults_left. "
            "You may use (consult question memory) to ask an isolated Articoder instance for a checked "
            "helper for the current public observation. It returns a callable program or None; call "
            "the helper with view and memory. The parent remains responsible for the chosen action. "
            "The Python primitives (points grid color) return coordinates [x y], and (pixel-changes old-grid "
            "new-grid) returns [x y old new] records. "
            "Use only defprog, let, if, fn, do, vector literals and the listed calls. In a let, each binding "
            "can reference earlier bindings. Use nested if for short-circuit conditions. "
            "Use public features and per-episode memory to adapt. Improve level completion first and then "
            "reduce actions to the same progress, then use fewer consultations. Use actual observations, "
            "with no fixed action traces. Prefer a concise change in each candidate. "
            "Available functions: " + ", ".join(capabilities()) + ".\n\nIncumbent:\n" + incumbent.source
            + "\n\nTraining evidence (rows are hexadecimal colors):\n" + json.dumps(evidence)
            + "\n\nRecent training challengers:\n" + json.dumps(history)
        )
        if previous:
            prompt += ("\n\nRepair your rejected proposal using this compiler diagnostic: " + previous["error"]
                       + "\n" + (previous["source"] or ""))
        call = model_call(journal, standard, prompt, "arc-trainer", "arc-policy")
        if "error" in call:
            raise RuntimeError(call["error"])
        return call["source"]

    return propose


def live_assistant():
    from subscription import subscription_client

    provider = None

    def assist(view, memory, question):
        nonlocal provider
        if provider is None:
            provider = subscription_client(prompt_limit=None)
        prompt = (
            "You are a guest Articoder instance in one ARC-AGI-3 episode. Return one checked "
            "(defprog arc-guest [view memory] ...) with a legal move and updated memory as "
            "[[id] memory] or [[6 x y] memory]. Use only the public frame and the parent's question. "
            "Public grid rows are hexadecimal colors. Checked forms are defprog, let, if, fn, do and "
            "vectors. Callable capabilities: " + ", ".join(capabilities()) + ".\n\n"
            + json.dumps({"view": view, "memory": memory, "question": question})
        )
        return provider(standard, prompt)

    return assist


def evaluate_saved(path, player, revisions, seeds):
    uri = (path / STORE).resolve().as_uri() + "?mode=ro"
    with closing(sqlite3.connect(uri, uri=True)) as db:
        space = Space(db, policy_capabilities())
        active = space.active(ROUTE, POLICY)
        if active is None:
            raise ValueError("No deployed Articoder player")
        lineage = space.history(active)
        selected = revisions or [active.id]
        if any(revision not in lineage for revision in selected):
            raise ValueError("Validation accepts revisions from the active player's lineage")
        games = [(game, seed) for game in VALIDATION for seed in seeds]
        return {
            "validation_games": list(VALIDATION),
            "revisions": [{
                "revision": revision,
                "trials": [player.trial(space.load(revision), task) for task in games],
            } for revision in selected],
        }


def argument_parser():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("--state", required=True, type=Path)
    parser.add_argument("--cache", type=Path, default=DEFAULT_CACHE)
    parser.add_argument("--steps", type=int, default=128)
    parser.add_argument("--consults", type=int, default=2)
    commands = parser.add_subparsers(dest="command", required=True)
    train = commands.add_parser("train")
    train.add_argument("--rounds", type=int, default=1)
    validate = commands.add_parser("validate")
    validate.add_argument("--revision", action="append", default=[])
    validate.add_argument("--seed", action="append", type=int)
    return parser


def main():
    parser = argument_parser()
    args = parser.parse_args()
    if not 1 <= args.steps <= 3000:
        parser.error("--steps must be between 1 and 3000")
    if not 0 <= args.consults <= 32:
        parser.error("--consults must be between 0 and 32 per episode")
    with redirect_stdout(sys.stderr):
        assistant = live_assistant() if args.consults else None
        player = Player(SDKWorlds(args.cache), args.steps, assistant, args.consults)
        if args.command == "train":
            if args.rounds < 0:
                parser.error("--rounds must be nonnegative")
            args.state.mkdir(parents=True, exist_ok=True)
            propose = live_proposer(args.state / "activity.sqlite3") if args.rounds else None
            with closing(open_store(args.state / STORE)) as db:
                trainer = Trainer(
                    db, player, [(game, 0) for game in TRAIN], [(game, 1) for game in TRAIN], propose,
                )
                result = trainer.run(args.rounds)
        else:
            result = evaluate_saved(args.state, player, args.revision, args.seed or [2])
    print(json.dumps(result, indent=2))
    return 0


if __name__ == "__main__":
    try:
        sys.exit(main())
    except (OSError, ValueError, RuntimeError, sqlite3.Error) as error:
        sys.exit(str(error))
