"""Train checked Articoder players on ARC and evaluate saved revisions separately."""

import argparse
from collections import Counter, OrderedDict, deque
from concurrent.futures import ThreadPoolExecutor
from contextlib import closing, redirect_stdout
from contextvars import copy_context
from functools import cache, lru_cache, partial
from hashlib import sha256
from itertools import zip_longest
import json
import operator
from pathlib import Path
import sqlite3
import sys
import zlib
from threading import Condition, Lock
from time import monotonic

import hy
from hy.models import Expression, Integer, Keyword, List, String, Symbol
from abstract.mail import lower_template_edit
from arc_sdk import DEFAULT_CACHE, SDKWorlds
from audit import Journal, model_call
from coder_context import estimate, usage as provider_usage
from inference import standard
from prog_eval import FuelExhausted, compile_prog, fuel_left, read_form, read_prog
from prog_live import drive_requests, run_requests
from prog_profile import profile_outer_bindings
from prog_search import attempt, pmap
from prog_store import Space
from releases import form_diff, open_store, replace_subtree
from run_budget import InsufficientTokens, RunBudget
from subscription import SubscriptionTimeout


ROOT = Path(__file__).resolve().parent
TRAIN = ("ar25", "bp35", "ft09", "ls20", "vc33")
VALIDATION = ("dc22", "tr87")
ROUTE = "arc-training"
POLICY = "arc-policy"
STORE = "policies.sqlite3"
POLICY_SIGNATURE = ("view", "memory")
PLAY_FUEL = 8_000_000
EVOLVE_FUEL = 8_000_000
INPUT_TOKENS = 1_000_000
OUTPUT_TOKENS = 100_000
WORKER_LIMIT = 32
REQUEST_INPUT_OVERHEAD = 11_000
REQUEST_OUTPUT_RESERVATION = 4096
TRAINER_REQUEST_TIMEOUT = 180
HISTORY_WORKER_SOURCE_LIMIT = 8000
TRAINING_INSPECTION_HISTORY_LIMIT = 4
TRAINING_ANALYSIS_FRAME_LIMIT = 32
INSPECTION_CACHE_FRAMES = 256
INSPECTION_CACHE_FRAME_BYTES = 32 * 1024
TRAINING_ANALYSIS_FUEL_PER_FRAME = 65536
TRAINING_ANALYSIS_RESULT_BYTES = 12_288
WORKER_ROLE_LIMIT = 60
WORKER_TASK_LIMIT = 4096
DELEGATION_LIMITS = (
    f"Delegate at most eight assignments per batch. Each role and task is a nonempty string, "
    f"up to {WORKER_ROLE_LIMIT} and {WORKER_TASK_LIMIT} characters respectively. "
)
REGION_OPERATIONS = (
    "(region grid x y width height) returns the pixels inside a rectangle as a flat row-major vector, "
    "clipped to the public grid. (in-region records x y width height) keeps the points or pixel changes "
    "inside that rectangle, preserving coordinates and order. (count-of values item) counts equal items in a vector. "
    "(components grid x y width height) lists four-connected same-color regions within that rectangle as "
    "[color area left top right bottom], in order of their first pixel, with inclusive grid coordinates. "
    "(run-starts values) returns [index,value] at each change. For a sequence of public frames, "
    "(grid-bands grids x y width height) shares exact hexadecimal row_patterns across up to 32 grids of pixels. "
    "Each frames entry is a list of [first_y,last_y,row_index] spans with inclusive original row numbers. "
)
GRAPH_OPERATIONS = (
    "(grid-edges width passable) builds four-neighbor edges from your row-major vector of passable cells. "
    "Truthy cells connect to their passable up, down, left and right neighbors. "
    "(distances-to edges goals) returns the shortest number of directed edges from each node to any goal, "
    "or -1 when unreachable. Build the graph from your observations. edges[i] lists i's outgoing neighbors; "
    "nodes are zero-based integers. Up to 4096 nodes and 32768 edges. "
)
POLICY_DATA_CONTRACT = (
    'Arithmetic and comparisons take exactly two operands. (put memory "key" value) returns a new '
    'map and requires a string key. For vectors, use (append items value), (get items index), '
    'map, or filter. (lookup table key default) requires a map. Check delegated results with '
    '(map? value) or (vector? value) before reading keys or calling len and iterating. '
    'For any and all, pass a vector or a pure predicate and a vector. '
    'Use True, False and None as literals and nested if forms for short-circuit conditions. '
    'Use (get view "key") to read public fields.'
)


class ArcModelBudget:
    def __init__(self, input_tokens, output_tokens):
        self.limits = (input_tokens, output_tokens)
        self.input = RunBudget(input_tokens, None)
        self.output = RunBudget(output_tokens, None)
        self.input_overhead = {}
        self.by_actor = {}
        self.lock = Condition()

    def begin_round(self):
        with self.lock:
            if any(allowance.snapshot()["tokens-reserved"] for allowance in (self.input, self.output)):
                raise RuntimeError("Cannot start an ARC round with model calls in flight")
            input_tokens, output_tokens = self.limits
            self.input = RunBudget(input_tokens, None)
            self.output = RunBudget(output_tokens, None)
            self.by_actor.clear()

    def call(self, provider, prompt, actor, stage, *, wait_for_inflight=False):
        prompt_tokens = estimate(len(prompt.encode()))
        output_hold = REQUEST_OUTPUT_RESERVATION
        with self.lock:
            while True:
                input_hold = prompt_tokens + self.input_overhead.get(stage, REQUEST_INPUT_OVERHEAD)
                for name, allowance, requested in (("input", self.input, input_hold), ("output", self.output, output_hold)):
                    balance = allowance.snapshot()
                    remaining = balance["tokens-left"]
                    if requested <= remaining:
                        continue
                    # Independent live requests can release unused reservations.
                    if wait_for_inflight and requested <= remaining + balance["tokens-reserved"]:
                        self.lock.wait()
                        break
                    raise InsufficientTokens(
                        f"ARC {name} token allowance cannot reserve {requested} tokens ({remaining} available)."
                    )
                else:
                    break
            self.input.reserve(input_hold)
            self.output.reserve(output_hold)
            totals = self.by_actor.setdefault(actor, Counter())
            totals["calls"] += 1

        usage = {}
        failed = True
        try:
            reply = model_call(provider, standard, prompt, actor, stage)
            usage = reply.get("usage") or {}
            failed = "error" in reply
            return reply
        finally:
            with self.lock:
                input_tokens = usage.get("input_tokens")
                if type(input_tokens) is int:
                    self.input_overhead[stage] = max(self.input_overhead.get(stage, REQUEST_INPUT_OVERHEAD),
                                                     input_tokens - prompt_tokens)
                self.input.settle(input_hold, {"input_tokens": input_tokens, "output_tokens": 0})
                self.output.settle(output_hold, {"input_tokens": 0, "output_tokens": usage.get("output_tokens")})
                self.lock.notify_all()
                if failed:
                    totals["failed_calls"] += 1
                for kind, hold in (("input", input_hold), ("output", output_hold)):
                    amount = usage.get(kind + "_tokens")
                    if type(amount) is int:
                        totals[kind + "_tokens"] += amount
                    else:
                        totals["estimated_" + kind + "_tokens"] += hold
                cached = provider_usage({"usage": usage})["cached_input"]
                if type(cached) is int and type(input_tokens) is int and 0 <= cached <= input_tokens:
                    totals["cached_input_tokens"] += cached
                    totals["calls_with_cache_usage"] += 1

    def report(self):
        with self.lock:
            return {"input": self.input.snapshot(), "output": self.output.snapshot()}

    def usage_by_actor(self):
        with self.lock:
            return {actor: dict(totals) for actor, totals in self.by_actor.items()}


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


def lookup(table, key, default):
    if type(table) is not dict:
        raise ValueError("lookup requires a map")
    return table.get(key, default)


def check_grid(grid):
    if len(grid) > 64 or any(len(row) > 64 for row in grid):
        raise ValueError("Frame operations accept grids up to 64 by 64")


def points(grid, color):
    check_grid(grid)
    return [[x, y] for y, row in enumerate(grid) if type(row) is not list or color in row
            for x, pixel in enumerate(row) if pixel == color]


def check_rectangle(x, y, width, height):
    if any(type(n) is not int for n in (x, y, width, height)) or width < 0 or height < 0:
        raise ValueError("A region takes integer coordinates and nonnegative dimensions")


def region(grid, x, y, width, height):
    check_grid(grid)
    check_rectangle(x, y, width, height)
    left, right = max(0, x), max(0, x + width)
    return [pixel for row in grid[max(0, y):max(0, y + height)] for pixel in row[left:right]]


def components(grid, x, y, width, height):
    check_grid(grid)
    check_rectangle(x, y, width, height)
    left, top = max(0, x), max(0, y)
    rows = [row[left:max(0, x + width)] for row in grid[top:max(0, y + height)]]
    stride = max(map(len, rows), default=0) + 2
    # A border of non-pixels also fills any missing cells of a short row.
    outside = 16
    pixels = bytearray([outside]) * (stride * (len(rows) + 2))
    for row_index, row in enumerate(rows, 1):
        if any(type(pixel) is not int or not 0 <= pixel < outside for pixel in row):
            raise ValueError("components requires integer pixel colors from 0 to 15")
        start = row_index * stride + 1
        pixels[start:start + len(row)] = bytes(row)
    regions = []
    for start, color in enumerate(pixels):
        if color == outside:
            continue
        pending = [start]
        pixels[start] = outside
        area = 0
        min_x = max_x = start % stride
        last = start
        while pending:
            position = pending.pop()
            area += 1
            column = position % stride
            min_x, max_x = min(min_x, column), max(max_x, column)
            last = max(last, position)
            for neighbor in (position - stride, position + stride, position - 1, position + 1):
                if pixels[neighbor] == color:
                    pixels[neighbor] = outside
                    pending.append(neighbor)
        regions.append([color, area, left + min_x - 1, top + start // stride - 1,
                        left + max_x - 1, top + last // stride - 1])
    return regions


def in_region(records, x, y, width, height):
    check_rectangle(x, y, width, height)
    if type(records) is not list or len(records) > 4096:
        raise ValueError("in-region takes a vector of up to 4096 points or pixel changes")
    right, bottom = x + width, y + height
    result = []
    for record in records:
        if type(record) not in (list, tuple) or len(record) not in (2, 4):
            raise ValueError("in-region requires [x y] coordinates or [x y old new] pixel changes")
        px, py = record[:2]
        if type(px) is not int or type(py) is not int:
            raise ValueError("in-region requires integer coordinates")
        if x <= px < right and y <= py < bottom:
            result.append(record)
    return result


def run_starts(values):
    if type(values) not in (list, tuple) or len(values) > 4096:
        raise ValueError("run-starts takes a vector of up to 4096 values")
    return [[i, value] for i, value in enumerate(values) if i == 0 or value != values[i - 1]]


def bounds(points):
    if not isinstance(points, list) or len(points) > 4096:
        raise ValueError("bounds accepts a vector of up to 4096 coordinates or pixel changes")
    if not points:
        return []
    try:
        columns = zip(*points, strict=True)
        if len(points[0]) == 4:
            xs, ys, _, _ = columns
        else:
            xs, ys = columns
    except (TypeError, ValueError):
        raise ValueError("bounds requires [x y] coordinates or [x y old new] pixel changes") from None
    if not all(type(value) is int for axis in (xs, ys) for value in axis):
        raise ValueError("bounds requires integer coordinates")
    return [min(xs), min(ys), max(xs), max(ys)]


def pixel_changes(before, after):
    check_grid(before)
    check_grid(after)
    return [
        [x, y, old, new]
        for y, (left, right) in enumerate(zip(before, after))
        if type(left) is not list or type(right) is not list or any(map(operator.ne, left, right))
        for x, (old, new) in enumerate(zip(left, right))
        if old != new
    ]


def grid_edges(width, passable):
    if type(width) is not int or not 1 <= width <= 4096 or type(passable) is not list or len(passable) > 4096:
        raise ValueError("grid-edges requires a row width from 1 to 4096 and a vector of up to 4096 cells")
    edges = []
    size = len(passable)
    for index, cell in enumerate(passable):
        neighbors = []
        if cell:
            if index >= width and passable[index - width]:
                neighbors.append(index - width)
            if index + width < size and passable[index + width]:
                neighbors.append(index + width)
            if index % width and passable[index - 1]:
                neighbors.append(index - 1)
            if (index + 1) % width and index + 1 < size and passable[index + 1]:
                neighbors.append(index + 1)
        edges.append(neighbors)
    return edges


def distances_to(edges, goals):
    """Multi-source breadth-first search over the reverse of a checked program's graph."""
    if type(edges) is not list or len(edges) > 4096 or type(goals) is not list or len(goals) > 4096:
        raise ValueError("distances-to takes adjacency and goal vectors of at most 4096 nodes")
    size = len(edges)
    incoming = [[] for _ in edges]
    edge_count = 0
    for node, neighbors in enumerate(edges):
        if type(neighbors) is not list:
            raise ValueError("Each node must list its outgoing neighbors in a vector")
        edge_count += len(neighbors)
        if edge_count > 32768:
            raise ValueError("distances-to accepts at most 32768 edges")
        for neighbor in neighbors:
            if type(neighbor) is not int or not 0 <= neighbor < size:
                raise ValueError("Neighbors must be integer node indices in the graph")
            incoming[neighbor].append(node)
    distances = [-1] * size
    queue = deque()
    for goal in goals:
        if type(goal) is not int or not 0 <= goal < size:
            raise ValueError("Goals must be integer node indices in the graph")
        if distances[goal] < 0:
            distances[goal] = 0
            queue.append(goal)
    while queue:
        node = queue.popleft()
        for parent in incoming[node]:
            if distances[parent] < 0:
                distances[parent] = distances[node] + 1
                queue.append(parent)
    return distances


def quantify(aggregate):
    def apply(values_or_predicate, values=None):
        if values is None:
            return aggregate(values_or_predicate)
        return aggregate(values_or_predicate(item) for item in values)

    return apply


def capabilities():
    return {
        "get": operator.getitem, "lookup": lookup,
        "put": put, "len": len, "contains": operator.contains,
        "map?": lambda value: type(value) is dict, "vector?": lambda value: type(value) is list,
        "append": lambda items, value: [*items, value],
        "points": points, "region": region, "components": components, "in-region": in_region, "count-of": list.count,
        "run-starts": run_starts, "grid-bands": grid_bands,
        "bounds": bounds, "pixel-changes": pixel_changes, "grid-edges": grid_edges, "distances-to": distances_to,
        "range": bounded_range, "map": lambda function, values: [function(x) for x in values],
        "filter": lambda function, values: [x for x in values if function(x)],
        "zip": lambda left, right: list(zip(left, right)), "sort": sorted,
        "min": min, "max": max, "abs": abs, "sum": sum, "all": quantify(all), "any": quantify(any),
        "+": integer_op(operator.add), "-": integer_op(operator.sub),
        "*": integer_op(operator.mul), "//": integer_op(operator.floordiv),
        "%": integer_op(operator.mod), "=": operator.eq, "!=": operator.ne,
        "<": operator.lt, "<=": operator.le, ">": operator.gt, ">=": operator.ge,
        "not": operator.not_,
    }


def program_form(name, language):
    if language == "python":
        from pyprogp.syntax import definition
        path = ROOT / "pyprogp" / "arc_programs" / (name.replace("-", "_") + ".py")
        return definition(path.read_text())
    if language != "lisp":
        raise ValueError(f"Unknown policy language: {language}")
    return read_prog((ROOT / f"{name}.arti").read_text())


def program(name, extra=None, fuel=4096, *, language="lisp"):
    return compile_prog(program_form(name, language), capabilities() | (extra or {}), fuel=fuel)


def need(name, *args):
    from prog_eval import Need

    return Need(name, *args)


@cache
def policy_capabilities(language="lisp"):
    checked_map = program("arc-map-checked", language=language)
    return capabilities() | {
        "map-checked": checked_map,
        "fuel-left": fuel_left,
        "delegate": lambda tasks: need("delegate", tasks),
        "try-worker": lambda worker, view, memory: need("try-worker", worker, view, memory),
        "probe": lambda moves: need("probe", moves),
        "remember-skill": lambda name, worker: need("remember-skill", name, worker),
        "skill": lambda name: need("skill", name),
    }


def frame_bytes(view, *, sort_keys=False):
    return json.dumps(view, sort_keys=sort_keys, separators=(",", ":")).encode()


def fingerprint(view):
    return sha256(frame_bytes(view, sort_keys=True)).hexdigest()


def recolor_view(frame, palette):
    frames = [[[palette[color] for color in row] for row in grid] for grid in frame["frames"]]
    return frame | {"frames": frames, "grid": frames[-1] if frames else []}


class PaletteSession:
    """Present a consistent color permutation of the official public frames."""
    def __init__(self, session, palette, game_id, expected_initial):
        self.session = session
        self.game_id = session.game_id
        if self.game_id != game_id:
            raise ValueError("The recorded game version is unavailable for the color comparison.")
        self.palette = palette
        self.expected_initial = expected_initial

    def view(self, frame):
        return recolor_view(frame, self.palette)

    def reset(self):
        frame = self.session.reset()
        if fingerprint(frame) != self.expected_initial:
            raise ValueError("The original training layout could not be reproduced for the color comparison.")
        return self.view(frame)

    def step(self, move):
        return self.view(self.session.step(move))


class PracticePosition:
    """Start every SDK session, including probes and verification, at a reproduced public position."""
    def __init__(self, player, task, game_id, initial, prefix, usage):
        self.player, self.task, self.game_id = player, task, game_id
        self.initial, self.prefix, self.usage = initial, prefix, usage

    def reset(self):
        state = self.player.replay_session(self.task, self.game_id, self.initial, self.prefix, usage=self.usage)
        if state is None:
            raise ValueError("The practice position could not be reproduced.")
        self.session, frame = state
        return frame

    def step(self, move):
        self.usage["steps_after_restart"] += 1
        return self.session.step(move)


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
        # Pixel rows usually fit as a whole. Check their integers once and
        # charge all the list slots and scalar values together.
        cost = 3 * len(value)
        if depth and budget >= cost:
            for item in value:
                if type(item) is not int or item.bit_length() > 128:
                    break
            else:
                return budget - cost - 1
        for item in value:
            if type(item) is int:
                # Pixel grids are the usual case. Charge the list slot and integer
                # exactly as the recursive scalar check does.
                if budget < 3 or depth == 0 or item.bit_length() > 128:
                    raise ValueError("Policy memory exceeds its data allowance")
                budget -= 3
            else:
                budget = memory_size(item, budget - 1, depth - 1)
        return budget - 1
    raise ValueError("Policy memory must contain plain data")


def worker_result(value, limit=256):
    """Keep a small plain return value, or report only its outer shape."""
    kind = type(value)
    try:
        memory_size(value, budget=limit)
        encoded = json.dumps(value, separators=(",", ":"))
        if len(encoded) <= limit:
            return {"value": json.loads(encoded)}
    except ValueError:
        pass
    if kind in (list, dict, str):
        return {"type": {list: "vector", dict: "map", str: "string"}[kind], "length": len(value)}
    return {"type": "callable" if callable(value) else kind.__name__}


def check_move(move, view):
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
    return move


def check_decision(decision, view):
    if type(decision) is not list or len(decision) != 2 or type(decision[1]) is not dict:
        raise ValueError("A policy must return [action memory]")
    move, memory = decision
    memory_size(memory)
    return check_move(move, view)


@lru_cache(maxsize=1024)
def hex_row(colors):
    return "".join(format(color, "x") for color in colors)


def row_bands(rows, start=0):
    spans = []
    for index, colors in enumerate(rows, start):
        row = hex_row(tuple(colors))
        if spans and row == spans[-1][2]:
            spans[-1][1] = index
        else:
            spans.append([index, index, row])
    return spans


def compact_view(view):
    return {key: view[key] for key in ("state", "levels", "total", "actions", "width", "height")} | {
        "grid_rows": row_bands(view["grid"])}


def grid_bands(grids, x, y, width, height):
    """Encode exact cropped public pixels, sharing identical rows across frames."""
    if type(grids) not in (list, tuple) or len(grids) > TRAINING_ANALYSIS_FRAME_LIMIT:
        raise ValueError(f"grid-bands takes a vector of up to {TRAINING_ANALYSIS_FRAME_LIMIT} grids")
    check_rectangle(x, y, width, height)
    left, right = max(0, x), max(0, x + width)
    top, bottom = max(0, y), max(0, y + height)
    patterns = {}
    frames = []
    for grid in grids:
        check_grid(grid)
        rows = [row[left:right] for row in grid[top:bottom]]
        if any(type(pixel) is not int or not 0 <= pixel <= 15 for row in rows for pixel in row):
            raise ValueError("grid-bands requires integer pixel colors from 0 to 15")
        frames.append([[first, last, patterns.setdefault(row, len(patterns))]
                       for first, last, row in row_bands(rows, top)])
    return {"x": left, "row_patterns": list(patterns), "frames": frames}


def training_observations(observations):
    """Share identical hexadecimal grid rows across one episode's prompt snapshots."""
    row_ids = {}
    encoded = {}
    for name, sample in observations.items():
        if not isinstance(sample, dict) or "grid_rows" not in sample:
            encoded[name] = sample
            continue
        spans = [[first, last, row_ids.setdefault(row, len(row_ids))]
                 for first, last, row in sample["grid_rows"]]
        encoded[name] = sample | {"grid_rows": spans}
    if not row_ids:
        return observations
    encoded["row_patterns"] = list(row_ids)
    # An episode with very few repeated rows can be shorter in its original form.
    if len(json.dumps(encoded, separators=(",", ":"))) >= len(json.dumps(observations, separators=(",", ":"))):
        return observations
    return encoded


def render_inspections(samples):
    """Share repeated rows of requested public views while preserving arbitrary measurement results."""
    original = json.dumps(samples, separators=(",", ":"))
    views = {i: sample["view"] for i, sample in enumerate(samples)
             if isinstance(sample.get("view"), dict) and "grid_rows" in sample["view"]}
    packed = training_observations(views)
    if "row_patterns" not in packed:
        return original
    observations = [sample | {"view": packed[i]} if i in views else sample
                    for i, sample in enumerate(samples)]
    shared = json.dumps({"row_patterns": packed["row_patterns"], "observations": observations},
                        separators=(",", ":"))
    return shared if len(shared) < len(original) else original


def challenger_feedback(incumbent, challenger, submitted_edit, text_limit):
    source = challenger.source[:text_limit]
    if submitted_edit.lstrip().startswith("(template-edit") and len(submitted_edit) < len(source):
        return {"template_edit_against_incumbent": submitted_edit}
    fallback = {"source" if source == challenger.source else "source_prefix": source}
    changes = []
    size = len('{"changes_from_incumbent":[]}')
    for change in form_diff(incumbent.runner.form, challenger.runner.form):
        edit = {"path": change[Keyword("path")],
                "before": hy.repr(change[Keyword("before")]).removeprefix("'"),
                "after": hy.repr(change[Keyword("after")]).removeprefix("'")}
        size += 1 + len(json.dumps(edit, separators=(",", ":")))
        if size >= len(source):
            return fallback
        changes.append(edit)
    return {"changes_from_incumbent": changes}


def outer_policy_bindings(incumbent):
    form = incumbent.runner.form
    if len(form) != 4 or not isinstance(form[3], Expression) or form[3][0] != Symbol("let"):
        return []
    bindings = form[3][1]
    return [(str(name), value) for name, value in zip(bindings[::2], bindings[1::2])]


def binding_names(chosen):
    if not isinstance(chosen, List) or not chosen or not all(isinstance(name, String) for name in chosen):
        raise ValueError("Supply a nonempty vector of incumbent binding names as strings.")
    return list(dict.fromkeys(map(str, chosen)))


def incumbent_context(incumbent, previous):
    """Supply exact policy source on a coding turn and an index during extended experiments."""
    full = "Incumbent:\n" + incumbent.source
    previous = previous or {}
    selected = previous.get("incumbent_bindings")
    if selected is None and (previous.get("diagnostic_streak", 0) < 2 or len(incumbent.source) < 8192):
        return full
    if selected == [] or (previous.get("error") and not previous.get("diagnostic_error")):
        return full
    bindings = outer_policy_bindings(incumbent)
    if not bindings:
        if selected:
            return full + "\nUnknown outer binding names: " + json.dumps(selected, ensure_ascii=False)
        return full
    names = " ".join(name for name, _ in bindings)
    index = (f"Incumbent {incumbent.id} outer let bindings in source order:\n{names}\n"
             'Read the complete source with (inspect-training "incumbent") or request exact binding '
             'expressions with (inspect-training "incumbent" ["name" ...]). To read code alongside your next '
             'experiment, append (bindings ["name" ...]) inside its inspect-training or probe-training form.')
    if selected:
        known = {name for name, _ in bindings}
        missing = [name for name in selected if name not in known]
        requested = set(selected)
        for name, value in bindings:
            if name in requested:
                index += "\n" + name + " " + hy.repr(value).removeprefix("'")
        if missing:
            message = "\nUnknown outer binding names: " + json.dumps(missing, ensure_ascii=False)
            return min((index, full), key=len) + message
    return index if len(index) < len(full) else full


def challenger_context(history, previous):
    """Keep full details for the inspected revision and comparison scores for the others."""
    if not previous or not previous.get("inspection_task"):
        return history
    selected = previous.get("show_challenger")
    if selected is None:
        selected = previous["inspections"][-1]["revision"]
    result = []
    for row in history:
        if row["revision"] == selected:
            result.append(row)
            continue
        trials = []
        for trial in row["trials"]:
            brief = {k: v for k, v in trial.items() if k in (
                "task", "stage", "state", "steps", "quality", "error", "instructions_to_progress", "trace_difference")}
            worker = trial.get("last_worker")
            if worker and worker.get("error"):
                brief["worker_error"] = worker["error"]
            trials.append(brief)
        result.append({"revision": row["revision"], "details_on_request": True, "trials": trials})
    return result


def training_evidence(rows, inspection_task=None):
    evidence = []
    for row in rows:
        detailed = inspection_task is None or row["task"] == inspection_task
        entry = {key: row[key] for key in ("task", "game_id", "state", "levels", "total", "steps", "error",
                                            "quality", "progress_steps", "probe_steps")}
        entry.update(fuel=row.get("fuel"), instructions_to_progress=row.get("instructions_to_progress"),
                     worker_count=len(row["workers"]), recent_moves=[event["move"] for event in row["trace"][-24:]])
        if "prior_deployed_levels" in row:
            entry["prior_deployed_levels"] = row["prior_deployed_levels"]
        if "earlier_experiment_error" in row:
            entry["earlier_experiment_error"] = row["earlier_experiment_error"]
        if "practice_color_check" in row:
            check = row["practice_color_check"]
            if (row["workers"] and "levels" in check.get("original", {})
                    and all("step" in worker for worker in row["workers"])):
                limit = check["move_limit"]
                progress = [(int(level), step) for level, step in row["progress_steps"].items() if step <= limit]
                last = max((step for _, step in progress), default=None)
                hires = [worker["step"] for worker in row["workers"] if worker["step"] < limit]
                check = check | {"with_workers": {
                    "levels": max((level for level, _ in progress), default=row["observations"]["initial"]["levels"]),
                    "moves": min(row["steps"], limit), "last_clear": last, "worker_count": len(hires),
                    "hired_after_last_clear": sum(step >= last for step in hires) if last is not None else None,
                }}
            entry["practice_color_check"] = check
        if "verified_probe_clear" in row:
            entry["verified_probe_clear"] = row["verified_probe_clear"]
        worker_tokens = Counter()
        for worker in row["workers"]:
            usage = worker.get("usage") or {}
            for side in ("input_tokens", "output_tokens"):
                if type(usage.get(side)) is int:
                    worker_tokens[side] += usage[side]
        if worker_tokens:
            entry["reported_worker_tokens"] = dict(worker_tokens)
        entry["workers"] = [{"role": item["role"], "error": item.get("error")} for item in row["workers"][-4:]]
        if detailed:
            entry["observations"] = training_observations(row["observations"])
            for worker, receipt in zip(entry["workers"], row["workers"][-4:]):
                worker["source"] = receipt.get("source", "")[:2500]
                if "step" in receipt:
                    worker["hired_after_moves"] = receipt["step"]
                if "try_worker" in receipt:
                    worker["try_worker"] = receipt["try_worker"]
                    next_step = receipt["try_worker"]["last"]["step"]
                    if next_step < len(row["trace"]):
                        worker["following_live_move"] = row["trace"][next_step]["move"]
        evidence.append(entry)
    return evidence


def view_delta(before, after):
    changes = pixel_changes(before["grid"], after["grid"])
    return {"changed": len(changes), "sample": changes[:24]}


def read_training_action(source):
    """Allow the final outer parenthesis to be implicit on a replay diagnostic."""
    try:
        return read_form(source), source
    except ValueError as original:
        # The checked reader still validates the whole request, including any
        # measurement program. Only inspect/probe envelopes use this shorthand.
        if not str(original).startswith("Incomplete program source. Expected ')'"):
            raise
        closed = source + "\n)"
        try:
            form = read_form(closed)
        except ValueError:
            raise original from None
        action = form
        if isinstance(form, Expression) and len(form) == 4 and form[0] == Symbol("with-training-note"):
            action = form[3]
        if isinstance(action, Expression) and action and action[0] in (Symbol("inspect-training"), Symbol("probe-training")):
            return form, closed
        raise


def training_probe_path(path):
    if isinstance(path, List) and path:
        if any(not isinstance(move, List) or not move or not all(isinstance(n, Integer) for n in move) for move in path):
            raise ValueError("Each fixed training probe move must be an integer vector.")
        return len(path), [list(map(int, move)) for move in path]
    if (isinstance(path, Expression) and len(path) == 3 and path[0] == Symbol("rollout")
            and isinstance(path[1], Integer) and path[1] > 0):
        driver = compile_prog(path[2], capabilities(), fuel=TRAINING_ANALYSIS_FUEL_PER_FRAME)
        if len(driver.form[2]) != 2:
            raise ValueError("A training rollout program takes a public view and a memory map.")
        return int(path[1]), driver
    raise ValueError("Supply a nonempty fixed move path or (rollout max-moves (defprog driver [view memory] ...)).")


def experiment_task(source):
    if not source or not source.lstrip().startswith(("(inspect-training", "(probe-training")):
        return None
    try:
        form, _ = read_training_action(source)
    except ValueError:
        return None
    if (isinstance(form, Expression) and len(form) >= 5 and form[0] in (Symbol("inspect-training"), Symbol("probe-training"))
            and isinstance(form[2], String) and isinstance(form[3], Integer)):
        return str(form[2]), int(form[3])
    return None


def training_analyzer(form, samples):
    analyzer = compile_prog(form, capabilities(), fuel=TRAINING_ANALYSIS_FUEL_PER_FRAME * samples)
    if len(analyzer.form[2]) != 1:
        raise ValueError("A training analysis program takes one vector of samples.")
    return analyzer


def analyze_samples(analyzer, samples):
    try:
        result = analyzer(samples)
    except (ValueError, TypeError, RuntimeError, IndexError, KeyError, ArithmeticError) as error:
        raise ValueError(f"Training analysis failed: {error}") from error
    return analysis_result(analyzer, result)


class OversizedAnalysis(ValueError):
    def __init__(self, encoded):
        self.encoded = encoded
        super().__init__(f"Training analysis returned {len(encoded)} bytes. Select fewer samples or summarize "
                         f"the result within {TRAINING_ANALYSIS_RESULT_BYTES} JSON bytes.")


def analysis_result(analyzer, result):
    try:
        memory_size(result)
    except ValueError as error:
        raise ValueError(f"Training analysis must return a bounded plain-data summary: {error}") from error
    encoded = json.dumps(result, separators=(",", ":"), ensure_ascii=True)
    if len(encoded) > TRAINING_ANALYSIS_RESULT_BYTES:
        raise OversizedAnalysis(encoded)
    return {"analysis": str(analyzer.form[1]), "result": result}


def diagnostic_score(trial):
    fields = ("state", "verified", "error", "levels", "total", "steps", "progress_steps",
              "instructions_to_progress", "sdk_calls")
    return {key: trial[key] for key in fields if key in trial} | {"worker_count": len(trial["workers"])}


def recorded_worker_replies(trial):
    replies = {}
    for worker in trial["workers"]:
        if "request_sha256" in worker:
            reply = {"source": worker["source"]} if "source" in worker else {"error": worker["error"]}
            replies[worker["request_sha256"], worker["request_index"]] = {"result": reply, "error": None}
    return replies


def first_color_choice(original, swapped):
    if original["verified"] and swapped["verified"]:
        for number, (left, right) in enumerate(zip_longest(original["trace"], swapped["trace"], fillvalue={}), 1):
            if left.get("move") != right.get("move"):
                return {"move_number": number, "original": left.get("move"), "swapped": right.get("move")}
    return None


def trace_difference(incumbent, challenger):
    for index, (before, after) in enumerate(zip(incumbent, challenger)):
        if before["move"] != after["move"] or before["frame"] != after["frame"]:
            break
    else:
        if len(incumbent) == len(challenger):
            return None
        index = min(len(incumbent), len(challenger))
    return {
        "action_number": index + 1,
        "incumbent_moves": [event["move"] for event in incumbent[index:index + 4]],
        "challenger_moves": [event["move"] for event in challenger[index:index + 4]],
    }


def decision_after_clear(trial, path):
    """Compare choices from the same public frame after the incumbent's last level gain."""
    levels = trial["levels"]
    progress = trial["progress_steps"]
    live = progress.get(levels, progress.get(str(levels)))
    if not live:
        return None
    frame = trial["trace"][live - 1]["frame"]
    for probe, event in enumerate(path, 1):
        if event["frame"] == frame:
            diff = trace_difference(trial["trace"][live:], path[probe:])
            if diff:
                return {"level": levels, "incumbent_frame_at": live, "probe_frame_at": probe,
                        "incumbent_choice_at": live + diff["action_number"],
                        "probe_choice_at": probe + diff["action_number"],
                        "incumbent_moves": diff["incumbent_moves"], "probe_moves": diff["challenger_moves"]}
            break
    return None


class Player:
    def __init__(self, worlds, steps, worker=None, worker_limit=0, probe_limit=0, fuel=PLAY_FUEL, *, game_jobs=1, language="lisp"):
        self.language = language
        self.worlds = worlds
        self.frame_bytes = SDKWorlds.frame_bytes if type(worlds) is SDKWorlds else frame_bytes
        self.frame_fingerprint = SDKWorlds.frame_fingerprint if type(worlds) is SDKWorlds else fingerprint
        self.steps = steps
        self.worker = worker
        self.worker_limit = worker_limit
        self.probe_limit = probe_limit
        self.fuel = fuel
        if type(game_jobs) is not int or game_jobs < 1:
            raise ValueError("game_jobs must be a positive integer")
        self.game_jobs = game_jobs
        self.play = program("arc-play", {"need": need, "fuel-left": fuel_left}, fuel=fuel, language=language)

    def trials(self, revision, tasks, comparison=None, *, profile=False):
        """Yield receipts in suite order, sharing paired worker replies per task."""
        tasks = list(tasks)
        keys = [tuple(task) for task in tasks]
        replies = [None if comparison is None else comparison.setdefault(key, {}) for key in keys]
        jobs = min(self.game_jobs, len(tasks))
        if jobs < 2 or len(keys) != len(set(keys)):
            for task, cache in zip(tasks, replies):
                yield self.trial(revision, task, cache, profile=profile)
            return
        # The policy's parallel delegate uses its own bounded worker pool.
        with ThreadPoolExecutor(max_workers=jobs) as pool:
            futures = [pool.submit(copy_context().run, self.trial, revision, task, cache, profile=profile)
                       for task, cache in zip(tasks, replies)]
            try:
                for future in futures:
                    yield future.result()
            finally:
                for future in futures:
                    future.cancel()

    def trial(self, revision, task, worker_replies=None, *, replay_only=False, observe_decision=None,
              profile=False, binding_observers=None):
        runner, binding_counts = (profile_outer_bindings(revision.runner, binding_observers)
                                  if profile or binding_observers else (revision, None))
        session = self.worlds(task)
        frame = session.reset()
        initial = self.frame_fingerprint(frame)
        samples = {"initial": compact_view(frame), "early_actions": []}
        trace = []
        fuel_remaining = self.fuel
        peak_decision = None
        bindings_to_progress = []
        progress = {}
        worker_calls = []
        request_counts = {}
        worker_receipts = {}
        running_workers = set()
        probe_steps = 0
        probe_sdk_calls = 0
        probe_resets = 0
        live_steps = 0
        effects = Counter()
        skills = {}

        def policy_view():
            return frame | {
                "workers_left": self.worker_limit - len(worker_calls),
                "probe_steps_left": self.probe_limit - probe_steps,
                "grid_rows": compact_view(frame)["grid_rows"],
            }

        def delegate(tasks):
            if type(tasks) is not list or len(tasks) > 8:
                raise ValueError("delegate takes up to eight [role task evidence] vectors")
            for task in tasks:
                if type(task) is not list or len(task) != 3:
                    raise ValueError("A delegation needs [role task evidence]")
                role, objective, evidence = task
                if type(role) is not str or not 1 <= len(role) <= WORKER_ROLE_LIMIT:
                    raise ValueError(f"Delegation role must be a string of 1 to {WORKER_ROLE_LIMIT} characters")
                if type(objective) is not str or not 1 <= len(objective) <= WORKER_TASK_LIMIT:
                    raise ValueError(f"Delegation task must be a string of 1 to {WORKER_TASK_LIMIT} characters")
                memory_size(evidence)
            allowed = self.worker_limit - len(worker_calls) if self.worker or replay_only else 0
            assigned = tasks[:allowed]
            view = compact_view(frame)

            def reply_slot(task):
                encoded = json.dumps([view, task], separators=(",", ":")).encode()
                digest = sha256(encoded).hexdigest()
                # Duplicate requests still draw independent replies within an episode.
                index = request_counts.get(digest, 0)
                request_counts[digest] = index + 1
                return digest, index

            def do_work(assignment):
                slot, task = assignment
                if worker_replies is not None and slot in worker_replies:
                    return worker_replies[slot], True
                return attempt(lambda work: self.worker(view, *work), task), False

            programs = []
            slots = [reply_slot(task) for task in assigned]
            if replay_only and slots and (worker_replies is None or any(slot not in worker_replies for slot in slots)):
                raise ValueError(f"No recorded reply for this worker request after {len(trace)} moves.")
            results = pmap(do_work, zip(slots, assigned))
            for (role, objective, _), slot, (result, reused) in zip(assigned, slots, results):
                receipt = {"step": len(trace), "role": role, "task": objective,
                           "request_sha256": slot[0], "request_index": slot[1]}
                worker_calls.append(receipt)
                try:
                    if result["error"] is not None:
                        raise ValueError(result["error"])
                    reply = result["result"]
                    receipt["usage"] = {} if reused else reply.get("usage", {})
                    if reused:
                        receipt["paired_reply"] = True
                    if "error" in reply:
                        raise ValueError(reply["error"])
                    receipt["source"] = reply["source"]
                    if worker_replies is not None and not reused:
                        worker_replies[slot] = {"result": reply, "error": None}
                    if self.language == "python" and not (replay_only and reply["source"].lstrip().startswith("(")):
                        from pyprogp.syntax import definition
                        form = definition(reply["source"])
                    else:
                        form = read_prog(reply["source"])
                    if str(form[0]) != "defprog" or str(form[1]) != "arc-worker" or tuple(map(str, form[2])) != POLICY_SIGNATURE:
                        raise ValueError("Expected an arc_worker definition with parameters view and memory")
                    worker = compile_prog(form, policy_capabilities(self.language))
                    worker_receipts[worker] = receipt
                    programs.append(worker)
                except (ValueError, TypeError, KeyError, SyntaxError) as error:
                    receipt["error"] = str(error)
                    programs.append(None)
            return programs + [None] * (len(tasks) - len(assigned))

        def probe(moves):
            nonlocal probe_steps, probe_sdk_calls, probe_resets
            if type(moves) is not list or len(moves) > self.probe_limit - probe_steps:
                raise ValueError("Probe exceeds the remaining trial action allowance")
            if not moves:
                return []
            branch = self.worlds(task)
            probe_resets += 1
            branch_frame = branch.reset()
            if branch.game_id != session.game_id or self.frame_fingerprint(branch_frame) != initial:
                return None
            for event in trace:
                probe_sdk_calls += 1
                branch_frame = branch.step(check_move(event["move"], branch_frame))
                if self.frame_fingerprint(branch_frame) != event["frame"]:
                    return None
            views = []
            for move in moves:
                if branch_frame["state"] != "NOT_FINISHED":
                    break
                checked = check_move(move, branch_frame)
                probe_steps += 1
                probe_sdk_calls += 1
                branch_frame = branch.step(checked)
                views.append(branch_frame)
            return views

        def use_skill(name, worker=None):
            if type(name) is not str or not 1 <= len(name) <= 60:
                raise ValueError("Use a short skill name")
            if worker is not None:
                if not callable(worker) or (name not in skills and len(skills) >= 32):
                    raise ValueError("A reusable skill requires a program and an available slot")
                skills[name] = worker
            return skills.get(name)

        def try_worker(pending, worker, view, memory):
            if not callable(worker) or worker not in worker_receipts or worker in running_workers:
                return None
            running_workers.add(worker)
            receipt = worker_receipts[worker]
            stats = receipt.setdefault("try_worker", {"calls": 0, "errors": 0, "instructions": 0})
            stats["calls"] += 1
            last = {"step": len(trace)}
            stats["last"] = last
            before = pending.remaining_fuel
            try:
                value = drive_requests(pending.start_child(worker, view, memory), advance)
                last["returned"] = worker_result(value)
                return value
            except FuelExhausted as error:
                stats["errors"] += 1
                last["error"] = str(error)
                raise
            except (ValueError, TypeError, RuntimeError, IndexError, KeyError, ArithmeticError) as error:
                stats["errors"] += 1
                last["error"] = receipt["error"] = str(error)
                return None
            finally:
                stats["instructions"] += before - pending.remaining_fuel
                running_workers.remove(worker)

        def advance(pending):
            nonlocal frame, fuel_remaining, peak_decision, live_steps
            request = pending.request
            effects[request.name] += 1
            if request.name == "delegate":
                return pending.resume(delegate(*request.args))
            if request.name == "try-worker":
                return pending.resume(try_worker(pending, *request.args))
            if request.name == "probe":
                return pending.resume(probe(*request.args))
            if request.name in ("skill", "remember-skill"):
                return pending.resume(use_skill(*request.args))
            if request.name != "step" or len(request.args) != 2:
                raise ValueError(f"Unexpected play effect: {request.name}")
            decision, remaining = request.args
            move = check_decision(decision, frame)
            if observe_decision is not None:
                observe_decision(len(trace) + 1, frame, move, decision[1])
            previous = frame
            live_steps += 1
            frame = session.step(move)
            cost = fuel_remaining - remaining
            fuel_remaining = remaining
            trace.append({"move": move, "frame": self.frame_fingerprint(frame), "fuel": cost})
            if peak_decision is None or cost > peak_decision["instructions"]:
                peak_decision = {"move_number": len(trace), "instructions": cost}
            if len(trace) <= 8:
                samples["early_actions"].append({"move": move, **view_delta(previous, frame)})
            level = frame["levels"]
            if level > previous["levels"]:
                if binding_counts and level > max(progress, default=-1):
                    bindings_to_progress[:] = [[name, count] for name, count in binding_counts.most_common(5)]
                progress.setdefault(level, len(trace))
                samples["last_clear"] = compact_view(frame)
            return pending.resume(policy_view())

        error = None
        try:
            run_requests(self.play, [runner, policy_view(), {}, self.steps], advance)
        except (ValueError, TypeError, RuntimeError, IndexError, KeyError, ArithmeticError) as exc:
            error = str(exc)
        samples["final"] = compact_view(frame)
        verification = Counter()
        verified = error is None and self.verify(task, session.game_id, initial, trace, verification)
        levels = max(progress, default=frame["levels"])
        won = frame["state"] == "WIN" and frame["levels"] == frame["total"]
        clear_step = progress.get(levels)
        return {
            "task": list(task), "game_id": session.game_id, "revision": revision.id,
            "state": frame["state"], "levels": levels, "total": frame["total"],
            "steps": len(trace), "progress_steps": progress, "initial": initial, "trace": trace,
            "verified": verified, "error": error, "workers": worker_calls, "worker_limit": self.worker_limit,
            "policy_effects": dict(effects),
            "instructions_to_progress": sum(event["fuel"] for event in trace[:clear_step]) if clear_step else None,
            "probe_steps": probe_steps, "probe_sdk_calls": probe_sdk_calls,
            "sdk_calls": {"live_resets": 1, "live_steps": live_steps, "probe_resets": probe_resets,
                          "probe_replay_steps": probe_sdk_calls - probe_steps, "probe_steps": probe_steps,
                          "verification_resets": verification["resets"],
                          "verification_steps": verification["replay_steps"]},
            "fuel": {"limit": self.fuel, "remaining_after_last_move": fuel_remaining, "peak_decision": peak_decision,
                     **({"bindings_to_progress": bindings_to_progress} if bindings_to_progress and verified else {})},
            "quality": [int(won), levels, -progress.get(levels, 0),
                        -probe_sdk_calls if levels else 0, -len(worker_calls) if levels else 0],
            "observations": samples,
        }

    def verify(self, task, game_id, initial, trace, usage=None):
        return self.replay(task, game_id, initial, trace, usage=usage) is not None

    def replay(self, task, game_id, initial, trace, observe=None, usage=None):
        state = self.replay_session(task, game_id, initial, trace, observe, usage)
        return state[1] if state else None

    def replay_session(self, task, game_id, initial, trace, observe=None, usage=None):
        session = self.worlds(task)
        if usage is not None:
            usage["resets"] += 1
        frame = session.reset()
        if session.game_id != game_id or self.frame_fingerprint(frame) != initial:
            return None
        if observe is not None:
            observe(0, frame)
        for action, event in enumerate(trace, 1):
            if frame["state"] != "NOT_FINISHED" or event["move"][0] not in frame["actions"]:
                return None
            if usage is not None:
                usage["replay_steps"] += 1
            frame = session.step(event["move"])
            if self.frame_fingerprint(frame) != event["frame"]:
                return None
            if observe is not None:
                observe(action, frame)
        return session, frame


class Trainer:
    def __init__(self, db, player, training, confirmation, propose, *, color_check_steps=0):
        if type(color_check_steps) is not int or color_check_steps < 0:
            raise ValueError("Practice color check steps must be a nonnegative integer")
        self.db = db
        self.player = player
        self.training = training
        self.confirmation = confirmation
        self.propose = propose
        self.space = Space(db, policy_capabilities(player.language))
        # Retries frequently inspect the same recent, immutable challenger revisions.
        self.recent_revision = lru_cache(maxsize=4)(self.space.load)
        self.prior_training_levels = lru_cache(maxsize=1)(self._prior_training_levels)
        self.better = program("arc-better", language=player.language)
        draft = program("arc-propose", {"need": need, "better?": self.better}, language=player.language)
        self.evolve = program("arc-evolve", {"need": need, "draft-policy": draft}, fuel=EVOLVE_FUEL, language=player.language)
        self.trials = 0
        self.trial_sdk_calls = Counter()
        self.policy_effects = Counter()
        self.evolution_effects = Counter()
        self.inspection_sdk = Counter()
        self.inspection_frames = OrderedDict()
        self.inspection_cache_hits = 0
        self.palette_sdk = Counter()
        self.color_check_steps = min(player.steps, color_check_steps)
        self.color_check_sdk = Counter()
        self.color_checks = {}
        self.worker_limit_sdk = Counter()
        self.probe_progress_sdk = Counter()
        self.restart_sdk = Counter()
        self.finish_checks = {}
        config = json.dumps({"training": training, "confirmation": confirmation, "steps": player.steps,
                             "workers": player.worker_limit, "probe_steps": player.probe_limit, "fuel": player.fuel})
        self.suite = "arc-train/" + sha256(config.encode()).hexdigest()
        with db:
            db.execute("CREATE TABLE IF NOT EXISTS arc_training (id INTEGER PRIMARY KEY, config TEXT NOT NULL)")
            db.execute("INSERT OR IGNORE INTO arc_training VALUES (1, ?)", (config,))
            stored_config, = db.execute("SELECT config FROM arc_training WHERE id=1").fetchone()
            if stored_config != config:
                previous = json.loads(stored_config)
                if (previous | {"workers": player.worker_limit}) != json.loads(config):
                    raise ValueError("Training scenarios or play allowances differ from this policy store")
                db.execute("UPDATE arc_training SET config=? WHERE id=1", (config,))
            db.execute(
                "CREATE TABLE IF NOT EXISTS arc_trials ("
                "id INTEGER PRIMARY KEY, stage TEXT NOT NULL, revision TEXT NOT NULL, receipt TEXT NOT NULL)"
            )
            db.execute("CREATE INDEX IF NOT EXISTS arc_trials_revision ON arc_trials(revision)")
            db.execute(
                "CREATE TABLE IF NOT EXISTS arc_proposals ("
                "id INTEGER PRIMARY KEY, incumbent TEXT NOT NULL, revision TEXT, source TEXT, error TEXT)"
            )
            db.execute(
                "CREATE TABLE IF NOT EXISTS arc_training_notes ("
                "proposal INTEGER PRIMARY KEY REFERENCES arc_proposals(id), topic TEXT NOT NULL, note TEXT NOT NULL)"
            )
            db.execute(
                "CREATE TABLE IF NOT EXISTS arc_tested_edits ("
                "proposal INTEGER PRIMARY KEY REFERENCES arc_proposals(id), revision TEXT NOT NULL REFERENCES revisions(id))"
            )
            db.execute(
                "CREATE TABLE IF NOT EXISTS arc_training_inspections ("
                "proposal INTEGER PRIMARY KEY REFERENCES arc_proposals(id), resets INTEGER NOT NULL, "
                "replay_steps INTEGER NOT NULL, branch_steps INTEGER NOT NULL)"
            )
            db.execute(
                "CREATE TABLE IF NOT EXISTS arc_training_branches ("
                "proposal INTEGER NOT NULL REFERENCES arc_proposals(id), branch INTEGER NOT NULL, "
                "revision TEXT NOT NULL, game TEXT NOT NULL, seed INTEGER NOT NULL, game_id TEXT NOT NULL, "
                "initial TEXT NOT NULL, trace TEXT NOT NULL, PRIMARY KEY(proposal,branch))"
            )
            db.execute(
                "CREATE TABLE IF NOT EXISTS arc_worker_limit_trials ("
                "proposal INTEGER PRIMARY KEY REFERENCES arc_proposals(id), baseline_trace TEXT NOT NULL, "
                "alternate TEXT NOT NULL)"
            )
            db.execute(
                "CREATE TABLE IF NOT EXISTS arc_palette_trials ("
                "proposal INTEGER PRIMARY KEY REFERENCES arc_proposals(id), "
                "palette TEXT NOT NULL, control TEXT NOT NULL, recolored TEXT NOT NULL)"
            )
            db.execute(
                "CREATE TABLE IF NOT EXISTS arc_color_checks (case_id TEXT PRIMARY KEY, revision TEXT NOT NULL, "
                "summary TEXT NOT NULL, control TEXT NOT NULL, recolored TEXT NOT NULL)"
            )
            db.execute("CREATE TABLE IF NOT EXISTS arc_scored_probe_paths (proposal INTEGER, branch INTEGER, "
                       "PRIMARY KEY(proposal,branch))")
            db.execute("CREATE TABLE IF NOT EXISTS arc_probe_clears (game TEXT, seed INTEGER, game_id TEXT, "
                       "initial TEXT, level INTEGER, steps INTEGER, proposal INTEGER, branch INTEGER, "
                       "revision TEXT, trace TEXT NOT NULL, PRIMARY KEY(game,seed,game_id,initial,level))")
            db.execute("CREATE TABLE IF NOT EXISTS arc_restart_trials (id INTEGER PRIMARY KEY, cache_key TEXT UNIQUE, "
                       "revision TEXT, summary TEXT NOT NULL, receipt TEXT NOT NULL)")
            db.execute("CREATE TABLE IF NOT EXISTS arc_analysis_results (proposal INTEGER PRIMARY KEY "
                       "REFERENCES arc_proposals(id), revision TEXT NOT NULL, result TEXT NOT NULL)")

    def _prior_training_levels(self, incumbent_id):
        """Latest verified practice score for matching layouts in each earlier deployment."""
        deployments = self.db.execute(
            "SELECT revision FROM deployments WHERE environment=? AND program=? AND suite=? AND revision<>? "
            "GROUP BY revision ORDER BY MAX(seq) DESC LIMIT 7", (ROUTE, POLICY, self.suite, incumbent_id),
        ).fetchall()
        previous = []
        for revision, in reversed(deployments):
            scores = {}
            for task, game_id, initial, levels in self.db.execute(
                "SELECT json_extract(receipt,'$.task'),json_extract(receipt,'$.game_id'),"
                "json_extract(receipt,'$.initial'),json_extract(receipt,'$.levels') FROM arc_trials "
                "WHERE revision=? AND stage='training' AND json_extract(receipt,'$.verified')=1 "
                "AND json_extract(receipt,'$.worker_limit')=? ORDER BY id", (revision, self.player.worker_limit),
            ):
                scores[tuple(json.loads(task)), game_id, initial] = levels
            previous.append(scores)
        return previous

    def evaluate(self, revision, tasks, stage, comparison=None):
        trials = []
        for trial in self.player.trials(revision, tasks, comparison, profile=stage == "training"):
            with self.db:
                self.db.execute(
                    "INSERT INTO arc_trials(stage,revision,receipt) VALUES (?,?,?)",
                    (stage, revision.id, json.dumps(trial, separators=(",", ":"))),
                )
            self.trials += 1
            self.trial_sdk_calls.update(trial["sdk_calls"])
            self.policy_effects.update(trial["policy_effects"])
            trials.append(trial)
        return trials

    def bootstrap(self):
        incumbent = self.space.active(ROUTE, POLICY)
        if incumbent is not None:
            return incumbent
        seed = self.space.commit(program_form("arc-policy", self.player.language))
        self.space.authorize(
            ROUTE, POLICY, self.suite,
            lambda revision: all(row["verified"] for row in self.evaluate(revision, self.confirmation, "bootstrap")),
        )
        self.space.activate(ROUTE, seed, None)
        return seed

    def publish(self, incumbent, challenger, tasks):
        comparison = {}
        baseline = self.evaluate(incumbent, tasks, "confirmation", comparison)
        passed = False

        def approve(revision):
            nonlocal passed
            result = self.evaluate(revision, tasks, "confirmation", comparison)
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

    def revise_training(self, incumbent, form, history):
        if not 3 <= len(form) <= 10 or not isinstance(form[1], String):
            raise ValueError('Use (revise-training "base" (template-edit pattern replacement) ...) with one to eight edits.')
        base = str(form[1])
        if base in ("incumbent", incumbent.id):
            revision = incumbent
        elif base in history:
            revision = self.recent_revision(base)
        else:
            raise ValueError("Choose the incumbent or a listed training challenger as the revision to edit.")
        return self.apply_training_edits(revision, form[2:], incumbent)

    def apply_training_edits(self, revision, edits, parent):
        source = revision.form
        for index, edit in enumerate(edits, 1):
            try:
                source = replace_subtree(source, *lower_template_edit(source, edit))
            except ValueError as error:
                raise ValueError(f"Training edit {index}: {error}") from error
        return self.space.commit(source, parent)

    def compare_workers(self, form, recordings):
        if (len(form) != 5 or not all(isinstance(arg, String) for arg in form[1:3])
                or not all(isinstance(arg, Integer) for arg in form[3:])):
            raise ValueError('Use (test-workers "revision" "game" seed worker-limit).')
        _, revision, game, seed, limit = form
        task = str(game), int(seed)
        baseline = recordings.get((str(revision), task))
        if baseline is None or not baseline["verified"]:
            raise ValueError("Choose an independently verified training episode in the current proposal context.")
        if not 0 <= limit <= baseline.get("worker_limit", self.player.worker_limit):
            raise ValueError("Choose a worker limit between zero and the recorded episode allowance.")
        replies = recorded_worker_replies(baseline)
        player = Player(self.player.worlds, self.player.steps, worker_limit=int(limit),
                        probe_limit=self.player.probe_limit, fuel=self.player.fuel, language=self.player.language)
        alternate = player.trial(self.recent_revision(baseline["revision"]), task, replies, replay_only=True)
        self.worker_limit_sdk.update(alternate["sdk_calls"])
        matched = alternate["game_id"] == baseline["game_id"] and alternate["initial"] == baseline["initial"]
        summary = {"task": list(task), "revision": baseline["revision"], "worker_limit": int(limit),
                   "recorded": diagnostic_score(baseline)}
        if matched and alternate["verified"]:
            summary["alternate"] = diagnostic_score(alternate)
        elif matched:
            summary["unavailable"] = alternate["error"] or "The training trace could not be verified."
        else:
            summary["unavailable"] = "The recorded training game version or starting layout changed."
        return [summary], (fingerprint(baseline["trace"]), alternate)

    def compare_palette(self, form, recordings):
        if len(form) not in (7, 8) or not all(isinstance(arg, String) for arg in form[1:3]) or not isinstance(form[3], Integer):
            raise ValueError('Use (test-palette "revision" "game" seed [16 colors] steps workers) or append (from action).')
        _, revision, game, seed, colors, moves, workers = form[:7]
        task = str(game), int(seed)
        recorded = recordings.get((str(revision), task))
        if recorded is None:
            raise ValueError("No matching training episode in the current proposal context.")
        if (not isinstance(colors, List) or len(colors) != 16 or not all(isinstance(color, Integer) for color in colors)
                or sorted(map(int, colors)) != list(range(16))):
            raise ValueError("The palette must contain each integer from 0 through 15 once.")
        if not isinstance(moves, Integer) or not 1 <= moves <= self.player.steps:
            raise ValueError(f"Choose one to {self.player.steps} live steps per color comparison episode.")
        if not isinstance(workers, Integer) or not 0 <= workers <= self.player.worker_limit:
            raise ValueError(f"Choose zero to {self.player.worker_limit} workers per color comparison episode.")
        start = 0
        if len(form) == 8:
            clause = form[7]
            if (not isinstance(clause, Expression) or len(clause) != 2 or clause[0] != Symbol("from")
                    or not isinstance(clause[1], Integer) or not 0 <= clause[1] <= len(recorded["trace"])):
                raise ValueError("Choose (from action) with an action number on the recorded practice path.")
            start = int(clause[1])
            if start + moves > self.player.steps:
                raise ValueError("The color comparison would exceed the remaining episode move allowance.")
        palette = list(map(int, colors))
        return self.play_palette(recorded, palette, int(moves), int(workers), self.palette_sdk, start)

    def play_palette(self, recorded, palette, moves, workers, usage, start=0):
        task = tuple(recorded["task"])
        policy = self.recent_revision(recorded["revision"])
        replies = {}
        trials = []
        prefix = recorded["trace"][:start] if start else []
        expected = prefix[-1]["frame"] if prefix else recorded["initial"]
        for mapping in (list(range(16)), palette):
            prefix_usage = Counter()

            def worlds(task):
                session = (PracticePosition(self.player, task, recorded["game_id"], recorded["initial"], prefix, prefix_usage)
                           if prefix else self.player.worlds(task))
                return PaletteSession(session, mapping, recorded["game_id"], expected)
            player = Player(worlds, int(moves), self.player.worker, int(workers), self.player.probe_limit, self.player.fuel, language=self.player.language)
            try:
                trial = player.trial(policy, task, replies)
            finally:
                if start:
                    usage["position_replay_steps"] += prefix_usage["replay_steps"]
            if start:
                trial["practice_from"] = start
            trials.append(trial)
            usage.update(trial["sdk_calls"])
        summary = {"task": list(task), "revision": policy.id, "palette": palette,
                   "step_limit": int(moves), "worker_limit": int(workers)}
        if start:
            summary.update(practice_from=start, first_changed_move=first_color_choice(*trials))
        for label, trial in zip(("control", "recolored"), trials):
            summary[label] = diagnostic_score(trial)
        return [summary], (palette, *trials)

    def practice_color_case(self, trial):
        if not trial["verified"] or not self.color_check_steps:
            return None
        populations = Counter()
        initial = trial["observations"]["initial"]
        for first, last, row in initial["grid_rows"]:
            if len(row) != initial["width"] or any(digit not in "0123456789abcdef" for digit in row):
                return None
            for digit, pixels in Counter(row).items():
                if digit != "0":
                    populations[int(digit, 16)] += (last - first + 1) * pixels
        colors = sorted(populations, key=lambda color: (-populations[color], color))[:2]
        if len(colors) < 2:
            return None
        case_id = fingerprint(["common-color-swap/v1", self.suite, trial["revision"], trial["task"],
                               trial["game_id"], trial["initial"], self.color_check_steps, colors])
        return case_id, colors

    def practice_color_check(self, trial):
        case = self.practice_color_case(trial)
        if case is None:
            return None
        case_id, colors = case
        cached = self.db.execute("SELECT summary FROM arc_color_checks WHERE case_id=?", (case_id,)).fetchone()
        if cached:
            summary = json.loads(cached[0])
            if "first_changed_move" not in summary:
                pair = self.db.execute("SELECT control,recolored FROM arc_color_checks WHERE case_id=?", (case_id,)).fetchone()
                summary["first_changed_move"] = first_color_choice(*map(json.loads, pair))
                with self.db:
                    self.db.execute("UPDATE arc_color_checks SET summary=? WHERE case_id=?",
                                    (json.dumps(summary, separators=(",", ":")), case_id))
            return summary
        moves = self.color_check_steps
        palette = list(range(16))
        a, b = colors
        palette[a], palette[b] = b, a
        summary = {"swapped_colors": colors, "move_limit": moves, "worker_limit": 0}
        try:
            _, (_, control, recolored) = self.play_palette(trial, palette, moves, 0, self.color_check_sdk)
        except (RuntimeError, ValueError, IndexError) as error:
            return summary | {"unavailable": str(error)}
        for label, outcome in (("original", control), ("swapped", recolored)):
            summary[label] = ({"levels": outcome["levels"], "moves": outcome["steps"],
                               "last_clear": max(outcome["progress_steps"].values(), default=None)}
                              if outcome["verified"] else {"unavailable": outcome["error"] or "Replay failed"})
        summary["first_changed_move"] = first_color_choice(control, recolored)
        with self.db:
            self.db.execute("INSERT OR IGNORE INTO arc_color_checks VALUES (?,?,?,?,?)",
                            (case_id, trial["revision"], *(json.dumps(value, separators=(",", ":"))
                                                         for value in (summary, control, recolored))))
        return summary

    def inspect_color_choice(self, trial, measurement, usage):
        case = self.practice_color_case(trial)
        row = None
        if case:
            row = self.db.execute("SELECT control,recolored FROM arc_color_checks WHERE case_id=?", (case[0],)).fetchone()
        if row is None:
            raise ValueError("No stored practice color comparison for this policy and layout.")
        original, swapped = map(json.loads, row)
        choice = first_color_choice(original, swapped)
        if choice is None:
            raise ValueError("The verified color comparison has no differing move to inspect.")
        stop = choice["move_number"] - 1
        palette = list(range(16))
        a, b = case[1]
        palette[a], palette[b] = b, a
        analyzer = training_analyzer(measurement, 2) if measurement is not None else None
        samples = []

        def observe(index, frame):
            recolored = recolor_view(frame, palette)
            expected = swapped["trace"][index - 1]["frame"] if index else swapped["initial"]
            if fingerprint(recolored) != expected:
                raise ValueError("The recolored practice observation could not be reproduced.")
            if index == stop:
                for label, view in (("original", frame), ("swapped", recolored)):
                    samples.append({"case": label, "move_number": stop + 1, "next_move": choice[label],
                                    "view": view if analyzer is not None else compact_view(view)})

        frame = self.player.replay(tuple(trial["task"]), original["game_id"], original["initial"],
                                   original["trace"][:stop], observe, usage)
        if frame is None:
            raise ValueError("The original practice observation could not be reproduced.")
        result = analyze_samples(analyzer, samples) if analyzer is not None else {"samples": samples}
        return [{"revision": trial["revision"], "task": trial["task"], "first_changed_move": choice, **result}]

    def is_active_policy(self, revision):
        return self.db.execute(
            "SELECT revision FROM deployments WHERE environment=? AND program=? ORDER BY seq DESC LIMIT 1",
            (ROUTE, POLICY),
        ).fetchone() == (revision,)

    def earlier_experiment_errors(self, tasks):
        failures = {}
        for proposal, source, error in self.db.execute(
            "SELECT id,source,error FROM arc_proposals WHERE error IS NOT NULL AND "
            "(ltrim(source) LIKE '(inspect-training%' OR ltrim(source) LIKE '(probe-training%') "
            "ORDER BY id DESC LIMIT 24"
        ):
            task = experiment_task(source)
            if task in tasks and task not in failures:
                failures[task] = {"proposal": proposal, "error": error}
        return failures

    def recall_experiment(self, proposal, tasks, measurement=None):
        row = self.db.execute("SELECT COALESCE(r.revision,p.incumbent),p.source,p.error,r.result FROM arc_proposals p "
                              "LEFT JOIN arc_analysis_results r ON r.proposal=p.id WHERE p.id=?", (proposal,)).fetchone()
        task = experiment_task(row[1]) if row else None
        if task not in tasks:
            raise ValueError("Choose a recorded inspection or probe on a current practice task.")
        info = {"revision": row[0], "task": list(task), "source_proposal": proposal}
        if measurement is not None:
            if row[3] is None:
                raise ValueError(f"That proposal has no saved result. Use (inspect-training {proposal}) "
                                 "to read the original request and repeat it on the matching training trace.")
            return info | analyze_samples(training_analyzer(measurement, 1), json.loads(row[3]))
        if row[3] is not None:
            info["saved_result_bytes"] = len(row[3])
        return info | {"source": row[1], "error": row[2]}

    def training_positions(self, trial):
        groups = {}
        for proposal, branch, depth, topic, note in self.db.execute(
            "SELECT b.proposal,b.branch,json_array_length(b.trace),n.topic,n.note FROM arc_training_branches b "
            "LEFT JOIN arc_training_notes n ON n.proposal=b.proposal "
            "WHERE b.game=? AND b.seed=? AND b.game_id=? AND b.initial=? AND (b.revision=? OR ?) "
            "ORDER BY b.proposal DESC,b.branch",
            (*trial["task"], trial["game_id"], trial["initial"], trial["revision"], self.is_active_policy(trial["revision"])),
        ):
            if proposal not in groups:
                if len(groups) == 6:
                    break
                groups[proposal] = {"proposal": proposal, "branches": []}
                if topic is not None:
                    groups[proposal].update(topic=topic, note=note)
            groups[proposal]["branches"].append([branch, depth])
        return list(groups.values())

    def store_probe_clear(self, identity, level, trace, proposal, branch):
        revision, game, seed, game_id, initial = identity
        self.db.execute(
            "INSERT INTO arc_probe_clears VALUES (?,?,?,?,?,?,?,?,?,?) "
            "ON CONFLICT(game,seed,game_id,initial,level) DO UPDATE SET steps=excluded.steps,proposal=excluded.proposal,"
            "branch=excluded.branch,revision=excluded.revision,trace=excluded.trace WHERE excluded.steps<arc_probe_clears.steps",
            (game, seed, game_id, initial, level, len(trace), proposal, branch, revision,
             json.dumps(trace, separators=(",", ":"))),
        )

    def score_saved_probe_paths(self, trial):
        """Recover clear events from historical practice paths after independently replaying their frame hashes."""
        case = (*trial["task"], trial["game_id"], trial["initial"])
        scored = []
        clears = {}
        known = {}
        for proposal, branch, revision, raw in self.db.execute(
            "SELECT b.proposal,b.branch,b.revision,b.trace FROM arc_training_branches b "
            "LEFT JOIN arc_scored_probe_paths s USING(proposal,branch) WHERE s.proposal IS NULL AND "
            "game=? AND seed=? AND game_id=? AND initial=? ORDER BY b.proposal,b.branch", case,
        ):
            trace = json.loads(raw)
            key = sha256(raw.encode()).digest()
            if key not in known:
                hits = {}
                previous_level = None

                def observe(step, frame):
                    nonlocal previous_level
                    level = frame["levels"]
                    if previous_level is not None and level > previous_level:
                        hits.setdefault(level, step)
                    previous_level = level

                state = self.player.replay_session(tuple(trial["task"]), trial["game_id"], trial["initial"],
                                                   trace, observe, self.probe_progress_sdk)
                known[key] = hits if state is not None else None
            if known[key] is None:
                continue
            scored.append((proposal, branch))
            for level, step in known[key].items():
                if level not in clears or step < len(clears[level][0]):
                    clears[level] = (trace[:step], revision, proposal, branch)
        with self.db:
            for level, (trace, revision, proposal, branch) in clears.items():
                self.store_probe_clear((revision, *case), level, trace, proposal, branch)
            self.db.executemany("INSERT OR IGNORE INTO arc_scored_probe_paths VALUES (?,?)", scored)

    def better_probe_clear(self, trial):
        row = self.db.execute(
            "SELECT level,steps,proposal,branch,revision,trace FROM arc_probe_clears "
            "WHERE game=? AND seed=? AND game_id=? AND initial=? AND level>? ORDER BY level DESC LIMIT 1",
            (*trial["task"], trial["game_id"], trial["initial"], trial["levels"]),
        ).fetchone()
        if row:
            clear = dict(zip(("level", "action_number", "proposal", "branch", "source_revision"), row[:5]))
            path = json.loads(row[5])
            difference = trace_difference(trial["trace"], path)
            if difference:
                clear["first_difference"] = {"action_number": difference["action_number"],
                                             "incumbent_moves": difference["incumbent_moves"],
                                             "probe_moves": difference["challenger_moves"]}
            last = clear["action_number"]
            first = min(difference["action_number"], last) if difference else last
            aligned = decision_after_clear(trial, path)
            if aligned:
                clear["after_incumbent_clear"] = aligned
                first = min(aligned["probe_choice_at"], last)
            positions = " ".join(map(str, sorted({first - 1, first, last - 1, last})))
            game, seed = trial["task"]
            clear["inspect"] = (f'(inspect-training "incumbent" {json.dumps(game)} {seed} '
                                f'(clear {clear["level"]} [{positions}]))')
            return clear

    def verify_probe_clears(self, discoveries):
        shortest = {}
        for branch, identity, level, route in discoveries:
            key = identity, level
            if key not in shortest or len(route) < len(shortest[key][1]):
                shortest[key] = branch, route
        verified = []
        for (identity, level), (branch, route) in shortest.items():
            _, game, seed, game_id, initial = identity
            best = self.db.execute("SELECT steps FROM arc_probe_clears WHERE game=? AND seed=? AND "
                                   "game_id=? AND initial=? AND level=?", (*identity[1:], level)).fetchone()
            if best and best[0] <= len(route):
                continue
            frame = self.player.replay((game, seed), game_id, initial, route, usage=self.probe_progress_sdk)
            if frame is not None and frame["levels"] == level:
                verified.append((branch, identity, level, route))
        return verified

    def restart_policy(self, trial, prefix, moves, workers=0):
        limit = min(self.player.probe_limit, TRAINING_ANALYSIS_FRAME_LIMIT, self.player.steps - len(prefix))
        if type(moves) is not int or not 1 <= moves <= limit:
            raise ValueError("Choose a positive restart length within the probe and remaining episode move allowances.")
        if type(workers) is not int or not 0 <= workers <= self.player.worker_limit:
            raise ValueError("Choose a worker count within the episode allowance.")
        if workers and self.player.worker is None:
            raise ValueError("This training run has no model worker provider.")
        task, game_id, initial = tuple(trial["task"]), trial["game_id"], trial["initial"]
        moves_and_frames = [[e["move"], e["frame"]] for e in prefix]
        case_id = fingerprint(["policy-restart/v1", self.suite, trial["revision"], task, game_id, initial,
                               moves_and_frames, moves, workers])
        if not workers:
            cached = self.db.execute("SELECT summary FROM arc_restart_trials WHERE cache_key=?", (case_id,)).fetchone()
            if cached:
                return json.loads(cached[0])

        def worlds(task):
            return PracticePosition(self.player, task, game_id, initial, prefix, self.restart_sdk)

        player = Player(worlds, moves, self.player.worker if workers else None, workers,
                        self.player.probe_limit, self.player.fuel, language=self.player.language)
        policy = self.recent_revision(trial["revision"])
        before = self.restart_sdk.copy()
        outcome = player.trial(policy, task)
        summary = {"start": len(prefix), "move_limit": moves, "worker_limit": workers, "memory": "empty",
                   "initial_levels": outcome["observations"]["initial"]["levels"], "levels": outcome["levels"],
                   "verified": outcome["verified"], "moves": [e["move"] for e in outcome["trace"]],
                   "worker_count": len(outcome["workers"])}
        if outcome["error"]:
            summary["error"] = outcome["error"]
        receipt = outcome | {"original_initial": initial, "prefix_sha256": fingerprint(moves_and_frames),
                             "restart_sdk_calls": dict(self.restart_sdk - before)}
        cache_key = case_id if not workers and outcome["verified"] else None
        with self.db:
            self.db.execute("INSERT OR IGNORE INTO arc_restart_trials(cache_key,revision,summary,receipt) VALUES (?,?,?,?)",
                            (cache_key, trial["revision"], json.dumps(summary, separators=(",", ":")),
                             json.dumps(receipt, separators=(",", ":"))))
        return summary

    def check_clear_finish(self, trial, clear):
        limit = min(self.player.probe_limit, clear["action_number"], TRAINING_ANALYSIS_FRAME_LIMIT)
        if not limit:
            return []
        row = self.db.execute("SELECT trace FROM arc_probe_clears WHERE game=? AND seed=? AND game_id=? "
                              "AND initial=? AND level=?", (*trial["task"], trial["game_id"], trial["initial"],
                                                            clear["level"])).fetchone()
        path = json.loads(row[0])
        tests = []
        depth = 1
        while depth <= limit:
            try:
                result = self.restart_policy(trial, path[:-depth], depth)
            except (ValueError, RuntimeError, IndexError) as error:
                tests.append({"start": len(path) - depth, "unavailable": str(error)})
                break
            tests.append(result | {"path_moves": [e["move"] for e in path[-depth:]]})
            if not result["verified"] or result["levels"] < clear["level"]:
                break
            depth *= 2
        return tests

    def inspect_decisions(self, trial, requested, measurement, usage):
        if len(requested) not in (2, 3) or measurement is None:
            raise ValueError("Supply (decisions action-numbers) and a measurement of the reconstructed decisions.")
        actions = requested[1] if isinstance(requested[1], List) else [requested[1]]
        if (not trial["verified"] or not 1 <= len(actions) <= TRAINING_ANALYSIS_FRAME_LIMIT
                or not all(isinstance(n, Integer) and 1 <= n <= len(trial["trace"]) for n in actions)):
            raise ValueError(f"Choose one to {TRAINING_ANALYSIS_FRAME_LIMIT} recorded moves, numbered from 1, in a verified training episode.")
        actions = dict.fromkeys(map(int, actions))
        analyzer = training_analyzer(measurement, len(actions))
        samples = {}
        memory = {}
        names = binding_names(requested[2]) if len(requested) == 3 else []
        current = {}
        next_move = 1

        def capture(name, value):
            if next_move in actions:
                current[name] = worker_result(value, limit=2048)

        def observe(number, view, move, next_memory):
            nonlocal memory, current, next_move
            if number in actions:
                samples[number] = {"action_number": number, "view": view, "move": move,
                                   "memory_before": memory, "memory_after": next_memory}
                if names:
                    samples[number]["bindings"] = current
            current = {}
            next_move = number + 1
            memory = next_memory

        end = max(actions)
        player = Player(self.player.worlds, end, worker_limit=trial.get("worker_limit", self.player.worker_limit),
                        probe_limit=self.player.probe_limit, fuel=self.player.fuel, language=self.player.language)
        observers = {name: partial(capture, name) for name in names}
        replay = player.trial(self.recent_revision(trial["revision"]), tuple(trial["task"]),
                              recorded_worker_replies(trial), replay_only=True, observe_decision=observe,
                              binding_observers=observers)
        for key, count in replay["sdk_calls"].items():
            usage["resets" if key.endswith("resets") else "replay_steps"] += count
        if (not replay["verified"] or replay["initial"] != trial["initial"] or replay["game_id"] != trial["game_id"]
                or trace_difference(trial["trace"][:end], replay["trace"]) is not None
                or (names and any("fuel" in old and old["fuel"] != new["fuel"]
                                  for old, new in zip(trial["trace"][:end], replay["trace"])))):
            raise ValueError("The recorded policy decisions could not be reproduced: " +
                             (replay["error"] or "the game, moves, or frames changed."))
        result = analyze_samples(analyzer, [samples[n] for n in actions])
        return [{"revision": trial["revision"], "task": trial["task"], "decisions": list(actions), **result}]

    def inspect_training(self, form, recordings, usage=None, branches=None, discoveries=None):
        probing = bool(form) and form[0] == Symbol("probe-training")
        arities = (6, 7) if probing else (5, 6)
        if len(form) not in arities or not all(isinstance(arg, String) for arg in form[1:3]) or not isinstance(form[3], Integer):
            raise ValueError('Use a revision, game, seed and recorded action for training inspection or probing.')
        _, revision, game, seed, requested = form[:5]
        task = (str(game), int(seed))
        trial = recordings.get((str(revision), task))
        clear_request = isinstance(requested, Expression) and requested and requested[0] == Symbol("clear")
        by_source = trial is None and clear_request
        if by_source:
            trial = recordings.get(("incumbent", task))
        if trial is None:
            baseline = recordings.get(("incumbent", task))
            discovery = self.better_probe_clear(baseline) if baseline is not None else None
            if discovery and discovery["source_revision"] == str(revision):
                raise ValueError("That revision is the source of a verified practice path. Inspect its decisions with "
                                 + discovery["inspect"])
            raise ValueError("No matching training episode in the current proposal context.")
        usage = Counter() if usage is None else usage
        if not probing and requested == String("color-choice"):
            return self.inspect_color_choice(trial, form[5] if len(form) == 6 else None, usage)
        if not probing and isinstance(requested, Expression) and requested and requested[0] == Symbol("decisions"):
            return self.inspect_decisions(trial, requested, form[5] if len(form) == 6 else None, usage)
        clear_info = {}
        if clear_request:
            if len(requested) != 3 or not isinstance(requested[1], Integer) or not 0 < requested[1] < 2**63:
                raise ValueError("Use (clear level action-number) or (clear level [action-numbers]).")
            clear, requested = int(requested[1]), requested[2]
            if not isinstance(requested, Integer) and (probing or not isinstance(requested, List)):
                raise ValueError("Choose an action number on the verified clear path.")
            row = self.db.execute("SELECT revision,trace FROM arc_probe_clears WHERE game=? AND seed=? AND game_id=? "
                                  "AND initial=? AND level=?", (*task, trial["game_id"], trial["initial"], clear)).fetchone()
            if row is None or (by_source and row[0] != str(revision)):
                raise ValueError("No verified practice probe path to that level for this source and layout.")
            clear_info = {"clear_path": clear}
            if row[0] != trial["revision"]:
                clear_info["position_source_revision"] = row[0]
            trial = trial | {"trace": json.loads(row[1])}
            if (by_source and probing and isinstance(form[5], Expression) and form[5]
                    and form[5][0] == Symbol("policy")):
                trial = trial | {"revision": str(revision)}
        if probing:
            results = self.probe_training(trial, requested, form[5], form[6] if len(form) == 7 else None,
                                          usage, branches, discoveries)
            results[0].update(clear_info)
            return results
        if len(form) == 5 and requested == String("positions"):
            return [{"revision": trial["revision"], "task": trial["task"], "positions": self.training_positions(trial)}]
        limit = TRAINING_ANALYSIS_FRAME_LIMIT if len(form) == 6 else TRAINING_INSPECTION_HISTORY_LIMIT
        actions = requested if isinstance(requested, List) else [requested]
        if not 1 <= len(actions) <= limit or not all(isinstance(action, Integer) for action in actions):
            raise ValueError(f"Request one to {limit} training action numbers.")
        actions = list(dict.fromkeys(map(int, actions)))
        analyzer = training_analyzer(form[5], len(actions)) if len(form) == 6 else None
        trace = trial["trace"]
        if not all(0 <= action <= len(trace) for action in actions):
            raise ValueError(f"Action number must be between 0 and {len(trace)} for this training replay.")
        views = self.inspection_views(task, trial, actions, usage)
        samples = [{
            "revision": trial["revision"], "task": trial["task"], "action_number": action,
            "move": trace[action - 1]["move"] if action else None,
            "next_move": trace[action]["move"] if action < len(trace) else None,
            "view": views[action] if analyzer is not None else compact_view(views[action]), **clear_info,
        } for action in actions]
        if analyzer is None:
            return samples
        result = analyze_samples(analyzer, samples)
        return [{"revision": trial["revision"], "task": trial["task"], "action_numbers": actions, **clear_info, **result}]

    def inspection_views(self, task, trial, actions, usage):
        """Read previously verified public frames or reproduce the missing prefix in the SDK."""
        trace = trial["trace"]
        path = (task, trial["game_id"], trial["initial"], fingerprint([[e["move"], e["frame"]] for e in trace]))
        views = {}
        for action in actions:
            key = path, action
            if key in self.inspection_frames:
                views[action] = json.loads(zlib.decompress(self.inspection_frames[key]))
                self.inspection_frames.move_to_end(key)
        self.inspection_cache_hits += len(views)
        missing = set(actions) - views.keys()
        if not missing:
            return views

        pending = deque(maxlen=INSPECTION_CACHE_FRAMES)

        def observe(action, frame):
            raw = self.player.frame_bytes(frame)
            if action in missing:
                views[action] = json.loads(raw)
            packed = zlib.compress(raw, 1)
            if len(packed) <= INSPECTION_CACHE_FRAME_BYTES:
                pending.append(((path, action), packed))

        if self.player.replay_session(task, trial["game_id"], trial["initial"], trace[:max(missing)], observe, usage) is None:
            raise ValueError("The recorded training observations could not be reproduced.")
        for key, packed in pending:
            self.inspection_frames[key] = packed
            self.inspection_frames.move_to_end(key)
            if len(self.inspection_frames) > INSPECTION_CACHE_FRAMES:
                self.inspection_frames.popitem(last=False)
        return views

    def run_probe_program(self, form, identity, trace, usage, branches, discoveries, limit):
        caps = capabilities() | {"try-move": lambda parent, move: need("try-move", parent, move),
                                 "map-checked": policy_capabilities(self.player.language)["map-checked"]}
        experiment = compile_prog(form, caps, fuel=TRAINING_ANALYSIS_FUEL_PER_FRAME * (1 + limit))
        if len(experiment.form[2]) != 1:
            raise ValueError("A training probe program takes one starting position with node and view fields.")
        _, game, seed, game_id, initial = identity
        routes = [[{"move": event["move"], "frame": event["frame"]} for event in trace]]
        leaves = set()

        def replay(node):
            state = self.player.replay_session((game, seed), game_id, initial, routes[node], usage=usage)
            if state is None:
                raise ValueError("The recorded training observations could not be reproduced.")
            return state

        current = 0
        session, frame = replay(current)

        def advance(pending):
            nonlocal current, session, frame
            parent, action = pending.request.args
            if type(parent) is not int or not 0 <= parent < len(routes):
                raise ValueError("Choose node 0 or a node already returned by try-move.")
            if len(routes) > limit:
                raise ValueError(f"A training probe program may try at most {limit} moves in total.")
            if len(routes[parent]) >= self.player.steps:
                raise ValueError("The continued path would exceed the episode move limit.")
            if parent != current:
                session, frame = replay(parent)
            if frame["state"] != "NOT_FINISHED":
                raise ValueError("The training probe starts in a terminal state.")
            move = check_move(action, frame)
            usage["branch_steps"] += 1
            previous_level = frame["levels"]
            frame = session.step(move)
            current = len(routes)
            routes.append([*routes[parent], {"move": move, "frame": self.player.frame_fingerprint(frame)}])
            if discoveries is not None and frame["levels"] > previous_level:
                discoveries.append((current, identity, frame["levels"], routes[current]))
            leaves.discard(parent)
            if frame["state"] == "NOT_FINISHED" and len(routes[current]) < self.player.steps:
                leaves.add(current)
            return pending.resume({"node": current, "view": frame})

        try:
            value = run_requests(experiment, [{"node": 0, "view": frame}], advance)
        except (ValueError, TypeError, RuntimeError, IndexError, KeyError, ArithmeticError) as error:
            raise ValueError(f"Training probe program failed: {error}") from error
        if branches is not None:
            branches.extend((node, identity, routes[node]) for node in sorted(leaves))
        return analysis_result(experiment, value)

    def probe_training(self, trial, prefix, paths, measurement, usage, branches=None, discoveries=None):
        identity = (trial["revision"], *trial["task"], trial["game_id"], trial["initial"])
        source_revision = trial["revision"]
        if isinstance(prefix, Integer) and 0 <= prefix <= len(trial["trace"]):
            trace = trial["trace"][:int(prefix)]
        elif (isinstance(prefix, List) and len(prefix) == 2 and all(isinstance(i, Integer) for i in prefix)
              and 0 < prefix[0] < 2**63 and 0 <= prefix[1] <= TRAINING_ANALYSIS_FRAME_LIMIT):
            row = self.db.execute(
                "SELECT revision,trace FROM arc_training_branches WHERE proposal=? AND branch=? AND (revision=? OR ?) "
                "AND game=? AND seed=? AND game_id=? AND initial=?",
                (*map(int, prefix), identity[0], self.is_active_policy(identity[0]), *identity[1:]),
            ).fetchone()
            if row is None:
                raise ValueError("No matching training continuation for this revision and starting layout.")
            source_revision, raw = row
            trace = json.loads(raw)
        else:
            raise ValueError("Start a training probe at a recorded action number or a [proposal branch] continuation.")
        info = {"revision": trial["revision"], "task": trial["task"], "probe_from": len(trace)}
        if source_revision != trial["revision"]:
            info["position_source_revision"] = source_revision
        limit = min(self.player.probe_limit, TRAINING_ANALYSIS_FRAME_LIMIT)
        if isinstance(paths, Expression) and paths and paths[0] == Symbol("policy"):
            if measurement is not None or len(paths) < 2 or not isinstance(paths[1], Integer):
                raise ValueError("Use (policy moves [workers] [template-edits...]) from this practice position.")
            has_workers = len(paths) > 2 and isinstance(paths[2], Integer)
            workers = int(paths[2]) if has_workers else 0
            edits = paths[3:] if has_workers else paths[2:]
            if len(edits) > 8 or any(not isinstance(edit, Expression) or not edit
                                     or edit[0] != Symbol("template-edit") for edit in edits):
                raise ValueError("A policy restart accepts up to eight (template-edit pattern replacement) forms.")
            if edits:
                original = self.recent_revision(trial["revision"])
                child = self.apply_training_edits(original, edits, original)
                info["edited_revision"] = child.id
                trial = trial | {"revision": child.id}
            restarted = self.restart_policy(trial, trace, int(paths[1]), workers)
            return [info | {"policy_restart": restarted}]
        if isinstance(paths, Expression) and paths and paths[0] == Symbol("defprog"):
            if measurement is not None:
                raise ValueError("Return the measurement directly from the training probe program.")
            return [info | self.run_probe_program(paths, identity, trace, usage, branches, discoveries, limit)]
        if isinstance(paths, Expression) and paths and paths[0] == Symbol("rollout"):
            paths = List([paths])
        if not isinstance(paths, List) or not 1 <= len(paths) <= 8:
            raise ValueError("Supply one to eight nonempty training probe paths.")
        plans = [training_probe_path(path) for path in paths]
        steps = sum(count for count, _ in plans)
        if steps > limit:
            raise ValueError(f"Training probe paths may contain at most {limit} moves in total.")
        analyzer = training_analyzer(measurement, 1 + steps) if measurement is not None else None
        samples = []
        outcomes = []
        if isinstance(prefix, List) and len(trace) + max(count for count, _ in plans) > self.player.steps:
            raise ValueError("The continued path would exceed the episode move limit.")
        prefix_route = [{"move": event["move"], "frame": event["frame"]} for event in trace]
        for branch, (count, path) in enumerate(plans):
            state = self.player.replay_session(tuple(trial["task"]), trial["game_id"], trial["initial"],
                                               trace, usage=usage)
            if state is None:
                raise ValueError("The recorded training observations could not be reproduced.")
            session, frame = state
            if frame["state"] != "NOT_FINISHED":
                raise ValueError("The training probe starts in a terminal state.")
            if analyzer is not None and not samples:
                samples.append({"branch": None, "step": 0, "move": None, "view": frame})
            suffix = []
            memory = {}
            for step in range(1, count + 1):
                if frame["state"] != "NOT_FINISHED":
                    break
                if callable(path):
                    try:
                        decision = path(frame, memory)
                        if decision is None:
                            break
                        move = check_decision(decision, frame)
                        memory = decision[1]
                    except (ValueError, TypeError, RuntimeError, IndexError, KeyError, ArithmeticError) as error:
                        raise ValueError(f"Training rollout {branch}, step {step}: {error}") from error
                else:
                    move = check_move(path[step - 1], frame)
                usage["branch_steps"] += 1
                previous = frame
                frame = session.step(move)
                if branches is not None or discoveries is not None:
                    suffix.append({"move": move, "frame": self.player.frame_fingerprint(frame)})
                if (discoveries is not None and frame["levels"] > previous["levels"]
                        and len(trace) + step <= self.player.steps):
                    discoveries.append((branch, identity, frame["levels"], prefix_route + suffix))
                event = {"branch": branch, "step": step, "move": move}
                if analyzer is None:
                    outcomes.append(event | {"state": frame["state"], "levels": frame["levels"], **view_delta(previous, frame)})
                else:
                    samples.append(event | {"view": frame})
            if branches is not None and suffix and frame["state"] == "NOT_FINISHED" and len(trace) + len(suffix) < self.player.steps:
                branches.append((branch, identity, prefix_route + suffix))
        result = {"result": outcomes} if analyzer is None else analyze_samples(analyzer, samples)
        return [info | result]

    def effect(self, pending, comparison=None, evaluated=None):
        request = pending.request
        self.evolution_effects[request.name] += 1
        if request.name == "evaluate":
            revision, tasks, stage = request.args
            trials = self.evaluate(revision, tasks, stage, comparison)
            if evaluated is not None and stage == "training" and all(
                trial["verified"] and all("source" in worker for worker in trial["workers"]) for trial in trials
            ):
                evaluated[revision.id] = [
                    {key: trial[key] for key in ("task", "quality", "verified", "instructions_to_progress")}
                    for trial in trials
                ]
            return pending.resume(trials)
        if request.name == "promote":
            return pending.resume(self.publish(*request.args))
        if request.name != "propose":
            raise ValueError(f"Unexpected training effect: {request.name}")
        incumbent, evidence, previous = request.args
        history = {}
        baseline_by_task = {tuple(trial["task"]): trial for trial in evidence}
        recordings = {(key, task): trial for task, trial in baseline_by_task.items() for key in ("incumbent", incumbent.id)}
        latest = previous["revision"] if previous else None
        worker_source_left = HISTORY_WORKER_SOURCE_LIMIT
        for revision, stage, receipt in self.db.execute(
            "WITH recent AS (SELECT revision FROM arc_trials "
            "WHERE stage IN ('training','confirmation') AND revision<>? "
            "GROUP BY revision ORDER BY MAX(id) DESC LIMIT 2) "
            "SELECT revision,stage,receipt FROM arc_trials WHERE revision IN recent "
            "AND stage IN ('training','confirmation') ORDER BY id DESC LIMIT 20", (incumbent.id,),
        ):
            trial = json.loads(receipt)
            if revision not in history:
                challenger = self.recent_revision(revision)
                proposal = self.db.execute(
                    "SELECT source FROM arc_proposals WHERE incumbent=? AND revision=? "
                    "AND source IS NOT NULL ORDER BY id DESC LIMIT 1", (incumbent.id, revision),
                ).fetchone()
                feedback = challenger_feedback(incumbent, challenger, proposal[0] if proposal else "",
                                               12000 if history else None)
                history[revision] = {"revision": revision, **feedback, "trials": []}
            summary = {key: trial[key] for key in ("task", "state", "steps", "quality", "error")} | {"stage": stage}
            if "worker_limit" in trial:
                summary["worker_limit"] = trial["worker_limit"]
            task = tuple(trial["task"])
            if stage == "training" and task in baseline_by_task and (revision, task) not in recordings:
                recordings[revision, task] = trial
                baseline = baseline_by_task[task]
                if latest is not None and revision == latest.id and baseline["initial"] == trial["initial"]:
                    summary["trace_difference"] = trace_difference(baseline["trace"], trial["trace"])
            if "fuel" in trial:
                summary["fuel"] = trial["fuel"]
            if "instructions_to_progress" in trial:
                summary["instructions_to_progress"] = trial["instructions_to_progress"]
            if trial["error"]:
                summary["recent_moves"] = [event["move"] for event in trial["trace"][-8:]]
            worker = next((item for item in reversed(trial["workers"]) if item.get("error")), None)
            if worker is None and trial["error"] and trial["workers"]:
                worker = trial["workers"][-1]
            if worker is not None:
                excerpt = worker.get("source", "")[:min(2500, worker_source_left)]
                worker_source_left -= len(excerpt)
                summary["last_worker"] = {
                    "role": worker["role"], "source": excerpt, "error": worker.get("error"),
                }
            history[revision]["trials"].append(summary)
        candidate = None
        source = None
        finished = False
        requested = []
        branches = []
        discoveries = []
        palette_trials = None
        worker_trial = None
        saved_analysis = None
        show_challenger = None
        incumbent_bindings = None
        diagnostic_action = False
        note = None
        usage = Counter()
        error = "The developer returned no policy"
        try:
            context = previous
            notes = self.db.execute(
                "SELECT n.proposal,topic,note,incumbent,length(r.result) FROM arc_training_notes n "
                "JOIN arc_proposals p ON p.id=n.proposal LEFT JOIN arc_analysis_results r ON r.proposal=n.proposal "
                "WHERE n.proposal IN (SELECT MAX(proposal) FROM arc_training_notes GROUP BY topic) "
                "ORDER BY n.proposal DESC LIMIT 6"
            ).fetchall()
            if notes:
                findings = []
                for proposal, topic, body, revision, result_bytes in notes:
                    finding = {"topic": topic, "note": body, "incumbent": revision}
                    if result_bytes is not None:
                        finding.update(source_proposal=proposal, saved_result_bytes=result_bytes)
                    for branch, game, seed, game_id, initial, depth in self.db.execute(
                        "SELECT branch,game,seed,game_id,initial,json_array_length(trace) FROM arc_training_branches "
                        "WHERE proposal=? ORDER BY branch", (proposal,),
                    ):
                        baseline = baseline_by_task.get((game, seed))
                        if baseline and (baseline["game_id"], baseline["initial"]) == (game_id, initial):
                            position = finding.setdefault("positions", {"task": [game, seed], "proposal": proposal, "branches": []})
                            position["branches"].append([branch, depth])
                    findings.append(finding)
                context = (previous or {"source": None, "revision": None, "error": None}) | {"training_notes": findings}
            past = self.prior_training_levels(incumbent.id)
            earlier_errors = {} if previous else self.earlier_experiment_errors(baseline_by_task)
            if not previous and self.color_check_steps:
                self.color_checks = {task: check for task, trial in baseline_by_task.items()
                                     if (check := self.practice_color_check(trial)) is not None}
            proposal_evidence = []
            for trial in evidence:
                task = tuple(trial["task"])
                if not previous:
                    self.score_saved_probe_paths(trial)
                discovery = self.better_probe_clear(trial)
                if discovery:
                    key = (trial["revision"], task, trial["game_id"], trial["initial"], discovery["proposal"],
                           discovery["branch"], discovery["level"])
                    if key not in self.finish_checks:
                        self.finish_checks[key] = self.check_clear_finish(trial, discovery)
                    discovery["policy_finishes"] = self.finish_checks[key]
                    trial = trial | {"verified_probe_clear": discovery}
                identity = (task, trial["game_id"], trial["initial"])
                levels = [scores.get(identity) for scores in past]
                if any(value is not None for value in levels):
                    trial = trial | {"prior_deployed_levels": levels}
                if task in earlier_errors:
                    trial = trial | {"earlier_experiment_error": earlier_errors[task]}
                if task in self.color_checks:
                    trial = trial | {"practice_color_check": self.color_checks[task]}
                proposal_evidence.append(trial)
            source = self.propose(incumbent, proposal_evidence, list(history.values()), context)
        except SubscriptionTimeout as exc:
            error = str(exc)
            print(f"Articoder policy proposal timed out: {error}", file=sys.stderr)
        if source:
            try:
                if self.player.language == "python":
                    from pyprogp.arc_language import training_source
                    source = training_source(source)
                form, source = read_training_action(source)
                if isinstance(form, Expression) and form and form[0] == Symbol("with-training-note"):
                    if (len(form) != 4 or not all(isinstance(arg, String) for arg in form[1:3])
                            or not 1 <= len(form[1]) <= 60 or not 1 <= len(form[2]) <= 768):
                        raise ValueError('Expected (with-training-note "topic" "finding" action), '
                                         'with up to 60 topic characters and 768 finding characters.')
                    note = str(form[1]), str(form[2])
                    form = form[3]
                    # Store the submitted action verbatim for later edits and repairs.
                    source = source.replace("\r\n", "\n").replace("\r", "\n")
                    lines = source.split("\n")
                    start = sum(len(line) + 1 for line in lines[:form.start_line - 1]) + form.start_column - 1
                    end = sum(len(line) + 1 for line in lines[:form.end_line - 1]) + form.end_column
                    source = source[start:end]
                diagnostic_action = (isinstance(form, Expression) and bool(form)
                                     and str(form[0]) in ("inspect-training", "probe-training", "test-workers", "test-palette"))
                if (diagnostic_action and form[0] in (Symbol("inspect-training"), Symbol("probe-training"))
                        and len(form) >= 3 and isinstance(form[-1], Expression) and form[-1]
                        and form[-1][0] == Symbol("bindings")):
                    clause = form[-1]
                    if len(clause) != 2:
                        raise ValueError('Use (bindings ["name" ...]) to read policy code with a training result.')
                    incumbent_bindings = binding_names(clause[1])
                    form = Expression(form[:-1])
                if form == Expression([Symbol("finish-round")]):
                    finished = True
                elif (isinstance(form, Expression) and len(form) in (2, 3) and form[0] == Symbol("inspect-training")
                      and isinstance(form[1], String) and str(form[1]) in ("incumbent", incumbent.id)):
                    incumbent_bindings = []
                    if len(form) == 3:
                        incumbent_bindings = binding_names(form[2])
                elif (isinstance(form, Expression) and len(form) in (2, 3) and form[0] == Symbol("inspect-training")
                      and isinstance(form[1], Integer) and 0 < form[1] < 2**63):
                    requested = [self.recall_experiment(int(form[1]), baseline_by_task, form[2] if len(form) == 3 else None)]
                elif isinstance(form, Expression) and len(form) == 2 and form[0] == Symbol("inspect-training"):
                    if isinstance(form[1], String) and str(form[1]) in history:
                        show_challenger = str(form[1])
                    else:
                        raise ValueError("Choose a listed training challenger to inspect.")
                elif isinstance(form, Expression) and form and form[0] in (Symbol("inspect-training"), Symbol("probe-training")):
                    requested = self.inspect_training(form, recordings, usage, branches, discoveries)
                    if note is not None:
                        value = requested[0]["result"] if len(requested) == 1 and "result" in requested[0] else requested
                        saved_analysis = json.dumps(value, separators=(",", ":"), ensure_ascii=True)
                elif isinstance(form, Expression) and form and form[0] == Symbol("test-workers"):
                    requested, worker_trial = self.compare_workers(form, recordings)
                elif isinstance(form, Expression) and form and form[0] == Symbol("test-palette"):
                    requested, palette_trials = self.compare_palette(form, recordings)
                elif isinstance(form, Expression) and form and form[0] == Symbol("template-edit"):
                    candidate = self.space.edit(incumbent, form)
                elif isinstance(form, Expression) and form and form[0] == Symbol("revise-training"):
                    candidate = self.revise_training(incumbent, form, history)
                elif isinstance(form, Expression) and form and form[0] == Symbol("submit-training"):
                    row = None
                    if len(form) == 2 and isinstance(form[1], Integer) and 0 < form[1] < 2**63:
                        row = self.db.execute(
                            "SELECT e.revision,p.source FROM arc_tested_edits e JOIN arc_proposals p ON p.id=e.proposal "
                            "JOIN revisions r ON r.id=e.revision WHERE e.proposal=? AND r.parent=? AND p.incumbent=?",
                            (int(form[1]), incumbent.id, incumbent.id),
                        ).fetchone()
                    if row is None or experiment_task(row[1]) not in baseline_by_task:
                        raise ValueError("Choose a verified practice edit tested against the current incumbent.")
                    candidate = self.recent_revision(row[0])
                else:
                    form = read_prog(source)
                    if str(form[1]) != POLICY or tuple(map(str, form[2])) != POLICY_SIGNATURE:
                        raise ValueError("Expected (defprog arc-policy [view memory] ...)")
                    candidate = self.space.commit(form, incumbent)
                error = None
            except (ValueError, TypeError, SyntaxError) as exc:
                error = str(exc)
                if isinstance(exc, OversizedAnalysis) and (task := experiment_task(source)) in baseline_by_task:
                    saved_analysis = exc.encoded
                    source_revision = incumbent.id if str(form[1]) == "incumbent" else str(form[1])
                    requested = [{"revision": source_revision, "task": list(task)}]
                    error += " The checked result is saved. Summarize it using the proposal number."
                print(f"Rejected Articoder policy proposal: {error}", file=sys.stderr)
        revision = candidate.id if candidate is not None else None
        if evaluated is not None and revision in evaluated and not self.better(evaluated[revision], evidence):
            error = f"Revision {revision} already failed the verified training comparison this round."
            candidate = None
        verified_clears = self.verify_probe_clears(discoveries)
        with self.db:
            proposal = self.db.execute(
                "INSERT INTO arc_proposals(incumbent,revision,source,error) VALUES (?,?,?,?)",
                (incumbent.id, revision, source, error),
            )
            if (requested and requested[0].get("edited_revision") and requested[0]["revision"] == incumbent.id
                    and requested[0]["policy_restart"]["verified"]):
                self.db.execute("INSERT INTO arc_tested_edits VALUES (?,?)",
                                (proposal.lastrowid, requested[0]["edited_revision"]))
                requested[0]["submit"] = f"(submit-training {proposal.lastrowid})"
            if saved_analysis is not None:
                self.db.execute("INSERT INTO arc_analysis_results VALUES (?,?,?)",
                                (proposal.lastrowid, requested[0]["revision"], saved_analysis))
                requested[0].update(source_proposal=proposal.lastrowid, saved_result_bytes=len(saved_analysis))
            if note is not None:
                self.db.execute("INSERT INTO arc_training_notes(proposal,topic,note) VALUES (?,?,?)",
                                (proposal.lastrowid, *note))
            if usage:
                self.db.execute("INSERT INTO arc_training_inspections VALUES (?,?,?,?)",
                                (proposal.lastrowid, usage["resets"], usage["replay_steps"], usage["branch_steps"]))
            if requested and branches:
                continuations = []
                for branch, identity, trace in branches:
                    handle = [proposal.lastrowid, branch]
                    self.db.execute("INSERT INTO arc_training_branches VALUES (?,?,?,?,?,?,?,?)",
                                    (*handle, *identity, json.dumps(trace, separators=(",", ":"))))
                    self.db.execute("INSERT INTO arc_scored_probe_paths VALUES (?,?)", handle)
                    continuations.append({"from": handle, "action_number": len(trace)})
                requested[0]["continuations"] = continuations
            for branch, identity, level, route in verified_clears:
                self.store_probe_clear(identity, level, route, proposal.lastrowid, branch)
            if worker_trial is not None:
                baseline_trace, alternate = worker_trial
                self.db.execute("INSERT INTO arc_worker_limit_trials VALUES (?,?,?)",
                                (proposal.lastrowid, baseline_trace, json.dumps(alternate, separators=(",", ":"))))
            if palette_trials is not None:
                self.db.execute("INSERT INTO arc_palette_trials VALUES (?,?,?,?)",
                                (proposal.lastrowid, *(json.dumps(item, separators=(",", ":")) for item in palette_trials)))
        self.inspection_sdk.update(usage)
        reply = {"revision": candidate, "source": source, "error": error, "finished": finished}
        if error and experiment_task(source) is not None:
            reply["proposal"] = proposal.lastrowid
        inspections = previous.get("inspections", []) if previous else []
        if diagnostic_action:
            streak = (previous or {}).get("diagnostic_streak", 0)
            reply["diagnostic_streak"] = streak + int(error is None)
            if error:
                reply["diagnostic_error"] = True
        if requested:
            inspections = [item for item in inspections if item not in requested] + requested
            inspections = inspections[-TRAINING_INSPECTION_HISTORY_LIMIT:]
        if show_challenger is not None:
            reply["show_challenger"] = show_challenger
        if incumbent_bindings is not None and error is None:
            reply["incumbent_bindings"] = incumbent_bindings
        if inspections:
            reply["inspections"] = inspections
            if candidate is None:
                reply["inspection_task"] = inspections[-1]["task"]
        return pending.resume(reply)

    def run(self, rounds, budget=None, *, attempt_limit=None):
        if attempt_limit is not None and (type(attempt_limit) is not int or attempt_limit < 1):
            raise ValueError("The proposal limit must be a positive integer")
        if budget is not None:
            budget.begin_round()
        incumbent = self.bootstrap()
        active = incumbent
        stopped = None
        round_reports = []
        # Preserve the retry bound for callers without a shared model allowance.
        if budget is None and attempt_limit is None:
            attempt_limit = 3
        for index in range(rounds):
            if index and budget is not None:
                budget.begin_round()
            previous = active.id
            stopped = None
            before_inspection = self.inspection_sdk.copy()
            self.inspection_frames.clear()
            self.inspection_cache_hits = 0
            before_probe_progress = self.probe_progress_sdk.copy()
            before_restart = self.restart_sdk.copy()
            self.finish_checks.clear()
            before_palette = self.palette_sdk.copy()
            before_color_check = self.color_check_sdk.copy()
            self.color_checks = {}
            before_worker_limit = self.worker_limit_sdk.copy()
            before_trials = self.trial_sdk_calls.copy()
            before_policy = self.policy_effects.copy()
            before_evolution = self.evolution_effects.copy()
            started = monotonic()
            try:
                comparison = {}
                evaluated = {}
                active = run_requests(self.evolve, [active, self.training, self.confirmation, attempt_limit],
                                      lambda pending: self.effect(pending, comparison, evaluated))
            except InsufficientTokens as error:
                stopped = str(error)
                active = self.space.active(ROUTE, POLICY)
            report = {"round": index + 1, "initial_revision": previous, "active_revision": active.id, "stopped": stopped}
            report["inspection_sdk"] = dict(self.inspection_sdk - before_inspection)
            if self.inspection_cache_hits:
                report["inspection_cached_frames"] = self.inspection_cache_hits
            report["probe_progress_sdk_calls"] = dict(self.probe_progress_sdk - before_probe_progress)
            report["policy_restart_sdk_calls"] = dict(self.restart_sdk - before_restart)
            report["palette_sdk_calls"] = dict(self.palette_sdk - before_palette)
            if self.color_check_steps:
                report["color_check_sdk_calls"] = dict(self.color_check_sdk - before_color_check)
                report["practice_color_checks"] = [{"task": list(task), **check} for task, check in self.color_checks.items()]
            report["worker_limit_sdk_calls"] = dict(self.worker_limit_sdk - before_worker_limit)
            report["trial_sdk_calls"] = dict(self.trial_sdk_calls - before_trials)
            report["policy_effects"] = dict(self.policy_effects - before_policy)
            report["evolution_effects"] = dict(self.evolution_effects - before_evolution)
            report["elapsed_seconds"] = monotonic() - started
            if budget is not None:
                report["model_budget"] = budget.report()
                report["model_usage"] = budget.usage_by_actor()
            round_reports.append(report)
        return {
            "initial_revision": incumbent.id, "active_revision": active.id,
            "lineage": self.space.history(active), "trials": self.trials, "trial_sdk_calls": dict(self.trial_sdk_calls),
            "training_games": sorted({game for game, _ in self.training}),
            "worker_limit": self.player.worker_limit,
            "stopped": stopped,
            "rounds": round_reports,
        }


def confirmation_headroom(remaining, usage, evidence):
    trainer = usage.get("arc-trainer", {})
    calls = trainer.get("calls", 0)
    worker_tokens = Counter()
    for trial in evidence:
        worker_tokens.update(trial.get("reported_worker_tokens", {}))
    estimates = []
    for side in ("input", "output"):
        key = side + "_tokens"
        spent = trainer.get(key, 0) + trainer.get("estimated_" + key, 0)
        if not calls or not spent:
            return ""
        available = max(0, remaining[side]["tokens-left"] - worker_tokens[key])
        estimates.append(available * calls // spent)
    return (f" At your average trainer usage so far, the balance covers about {min(estimates)} more trainer "
            f"requests including this one after allowing for one similar fresh baseline worker draw "
            f"({worker_tokens['input_tokens']} input and {worker_tokens['output_tokens']} output tokens reported). "
            "Changed worker requests can cost extra. An edit can enter practice and confirmation immediately. "
            "A training note can carry unfinished experiments into the next round.")


def live_proposer(path, budget, worker_limit=WORKER_LIMIT, probe_limit=16):
    from subscription import subscription_client

    journal = Journal(subscription_client(prompt_limit=None, request_timeout=TRAINER_REQUEST_TIMEOUT), path, "subscription")

    def propose(incumbent, rows, history, previous):
        remaining = budget.report()
        evidence = training_evidence(rows, previous.get("inspection_task") if previous else None)
        history = challenger_context(history, previous)
        prompt = (
            "You are Articoder. Evolve yourself into a specialized ARC-AGI-3 harness, using only your "
            "training episodes for development and selection. An independent evaluator will run your saved "
            "harness revisions on a held-out set of games. Your feedback contains only training evidence. "
            "Policies in the same training comparison share replies for identical worker requests. "
            "Confirmation draws a fresh set of worker replies. "
            f"Each episode may delegate up to {worker_limit} worker calls within the shared token allowance. "
            "Develop a harness that transfers to unfamiliar games through its own observation and adaptation. "
            "Public layouts can repeat across seeds. Test whether a decision depends on a particular layout or color ID. "
            "Combine efficient Python-backed frame primitives with checked Lisp policy logic and prog/Articoder "
            "child instances for AI work. The checked harness includes the coder and decides when to decompose "
            "the problem, delegate, test a hypothesis, reuse skills, or act directly. Use local computation "
            "for routine work and spend worker calls where they improve decisions. "
            "Return one bare Lisp form. Prefer (template-edit pattern replacement) for a local change to "
            "Incumbent below. The pattern must match exactly one subtree. Use (? name) to capture a subtree "
            "in the pattern and reuse it in the replacement. To repair a listed training challenger or make "
            'several related changes, use (revise-training "base" (template-edit pattern replacement) ...), '
            'where base is "incumbent" or the full listed revision ID. Up to eight edits apply in order to '
            "that base. The result is checked as one child of the current incumbent. For broader changes, return "
            "(defprog arc-policy [view memory] ...). Use the remaining round budget to refine a rejected "
            "proposal or try a different approach. Return (finish-round) to end this round with Incumbent "
            "when another attempt is unlikely to help. "
            "The policy sees only public view and its own memory; start with an empty map each episode. "
            "Return [[id] new-memory] for simple moves or [[6 x y] new-memory] for a click. "
            "Use (fuel-left) to read the remaining checked instruction allowance and limit expensive work. "
            "The fuel receipt shows the peak instructions for a recorded move and the allowance after the last move. "
            "bindings_to_progress ranks the five outer let bindings that spent the most checked instructions "
            "through the last level clear, including work they invoked. (body) covers the final let body. "
            "Use those measurements when choosing a fuel margin or a cheaper decision path. "
            "Detailed training worker receipts show when the worker was hired. For try-worker calls, compare "
            "its last returned data to the following live move and check its total instructions and errors. "
            "Return None to end the episode with its current replayable progress. "
            "View keys: state, levels, total, actions, grid, frames, grid_rows, width, height, "
            "workers_left, and probe_steps_left. (delegate [[role task evidence] ...]) splits work among "
            "independent Articoder workers in parallel. It returns checked callables or None in submission "
            f"order. {DELEGATION_LIMITS}Workers receive the public frame and plain task evidence, and when called with view and "
            "memory can return data or delegate further within the same episode budget. Use "
            "(try-worker worker view memory) to run a delegated worker and receive None on a worker runtime error. "
            "Choose a fallback when a worker returns None. The call still uses the episode's fuel and effect budgets. Use "
            "(remember-skill name worker) and (skill name) to retain and retrieve a worker across moves. "
            "(probe [move ...]) tries actions on a fresh replay of the current session and returns the public "
            "successor views, or None if the original trace does not reproduce. Probes leave the live session "
            "at its original state. Your checked harness chooses the actual move. Invoke workers and probe "
            "from checked code. For effectful callbacks use (map-checked callback items). Ordinary "
            "map and filter only support pure callbacks. "
            "The Python primitives (points grid color) return coordinates [x y], and (pixel-changes old-grid "
            "new-grid) returns [x y old new] records. (bounds coordinates) returns [left top right bottom], "
            "or [] for an empty collection. It also accepts pixel-changes records directly. "
            f"{REGION_OPERATIONS}{GRAPH_OPERATIONS}"
            "Use only defprog, let, if, fn, do, vector literals and the listed calls. In a let, each binding "
            "can reference earlier bindings. Use nested if for short-circuit conditions. "
            f"{POLICY_DATA_CONTRACT} "
            "Recent challengers may include template_edit_against_incumbent, the exact checked edit "
            "that produced the challenger from the Incumbent below. changes_from_incumbent lists exact "
            "subtree replacements at zero-based paths in Incumbent. Other candidates carry source or "
            "a labeled source prefix. Use runtime errors and worker receipts to repair a "
            'candidate when it showed useful training progress. For an entry with details_on_request, '
            'return (inspect-training "full-listed-revision-ID") to see its available source, edits and trial '
            'details without replaying the game. '
            "The last challenger's trace_difference gives the first differing action or frame versus the "
            "incumbent on the same training task, with up to four moves per policy starting there. "
            "A null difference means the recorded moves and frames match. "
            'To see a public observation at a recorded step, return (inspect-training "revision" "game" seed '
            'action-number) and read the result in the next prompt. Use "incumbent" or a listed challenger '
            'revision, a recorded training seed, and action number 0 for the initial view. The incumbent also accepts its full revision ID. '
            f"Supply a vector such as [29 30] to compare up to {TRAINING_INSPECTION_HISTORY_LIMIT} steps from one replay. "
            "To measure a trace locally, append (defprog measurement [samples] ...) to inspect-training. "
            f"Select up to {TRAINING_ANALYSIS_FRAME_LIMIT} steps. Each sample has action_number, move and view; "
            "its view contains the public grid. Your pure checked program can use points, pixel-changes, map "
            f"and the other data operations. Return a plain-data summary of at most {TRAINING_ANALYSIS_RESULT_BYTES} JSON bytes. "
            'To inspect your own decision state, select (decisions [move-numbers]) with a measurement. '
            'Moves start at 1. Each sample has the public view before the move, the chosen move, action_number, '
            'memory_before and memory_after. The stored policy replays its recorded workers with zero new model calls. '
            'To see intermediate values, use (decisions [move-numbers] ["binding" ...]). In each sample, '
            'bindings maps the chosen outer let names to {value: data} or the type and length of a larger value. '
            f"The last {TRAINING_INSPECTION_HISTORY_LIMIT} requested observations carry across retries in the round. "
            "When grouped under observations, integer rows in their public views index the shared row_patterns. "
            "After an inspection the baseline includes detailed observations for that training task "
            "and outcomes for every task. You may inspect any listed training episode. "
            'Append (bindings ["name" ...]) to an inspection or probe to receive exact incumbent code '
            'with the experiment result in one turn. '
            'To test alternative moves from a recorded training position, return (probe-training "revision" "game" '
            'seed action-number paths), e.g. paths [[[1]] [[2] [1]]]. '
            f'Use up to eight paths and {min(probe_limit, TRAINING_ANALYSIS_FRAME_LIMIT)} moves total. Each path starts from the same verified '
            'position in a fresh SDK session and stops on terminal state. Read branch (zero-based), step, move, '
            'state, levels, and pixel changes in the result. A path can also be (rollout max-moves '
            '(defprog driver [view memory] ...)). This pure checked driver observes each successor and returns '
            '[move new-memory] or None to stop; memory starts empty per branch. Its move limit counts toward '
            'the same total. Append a pure (defprog measure [samples] ...) '
            'to examine full views. Its first sample is the common start with branch None and step 0; subsequent '
            'samples identify the branch, step and move. Each unfinished path can return a continuation. '
            'Pass its from pair [proposal branch] in place of action-number to replay and verify that path '
            'before testing new moves, up to the episode move limit. The incumbent can resume earlier policies\' '
            'public training paths on the same game, seed and starting frame. Your training notes include matching '
            'positions, with branches listed as [branch, action-number]. To find the six most recent sets for a '
            'task, use (inspect-training "incumbent" "game" seed "positions"). '
            'Use (inspect-training proposal-number) to retrieve your own earlier inspection or probe source and '
            'its recorded error. A round’s first training evidence identifies recent failed experiments by number. '
            'When saved_result_bytes is present, (inspect-training proposal-number (defprog summary [result] ...)) '
            'reads the complete saved result locally. Select entries or compute a smaller answer with zero SDK or worker calls. '
            'verified_probe_clear is a public training experiment that independently reproduced a level beyond '
            'the policy baseline. after_incumbent_clear compares paths from a matching public frame at the last '
            'level the incumbent cleared, even when the paths reached it on different moves. The inspect form selects '
            'the first differing decision after that match when available and the level '
            'transition. Run it directly or append a measurement. Each inspected view has the move that led to it '
            'and next_move chosen from it, or None at the end of the path. Use (clear level [action-numbers]) in place of action-number; '
            'probe alternatives from (clear level action-number). Infer the decisions from visible changes and '
            'test a reusable rule in the policy. '
            'policy_finishes runs your incumbent with fresh memory and zero workers from verified positions just '
            'before the clear. It starts one move back and doubles the distance until the first failed finish. '
            'Compare its moves with path_moves. To test any listed policy from a recorded position, pass '
            '(policy moves) or (policy moves workers) instead of paths in probe-training. Set workers only when '
            'you need live delegation; the same round token allowance applies. '
            'To try a policy change at that position, append up to eight template-edit forms inside (policy ...). '
            'The edited harness starts with empty memory and runs under the same probe limits. A verified '
            'edit of the incumbent returns a submit form. Return it to test the exact child on full games '
            'and enter fresh confirmation. '
            'For adaptive branching in one request, replace paths with (defprog experiment [root] ...). '
            'The root has node 0 and a public view. (try-move parent-node move) returns a fresh node and view. '
            'Compare siblings, then extend the most promising node using what you observed. Use map-checked '
            'for effectful callbacks. Return a small plain-data finding. Unfinished leaves get continuation handles. '
            'Probes are experiments and do not select a policy. '
            'Use (test-workers "revision" "game" seed worker-limit) to compare a recorded training episode '
            'against the same harness with fewer workers. It makes zero new model calls. Exact recorded '
            'worker requests retain their replies; a missing request makes the comparison unavailable. '
            'To test dependence on color IDs on a recorded training game, use (test-palette "revision" "game" seed '
            '[16 colors] moves workers). Supply a permutation of 0..15. The original and recolored public frames '
            'use the same rules, layout and explicit per-episode move and worker limits. Zero workers isolates '
            'local policy logic. Append (from action-number) to start both policies with empty memory at the same '
            'reproduced practice position, for example immediately after a clear. Both runs share the round model '
            'allowance. Their results are diagnostic. '
            'practice_color_check compares a worker-free original with a swap of its two most common nonzero '
            'initial colors at the same move limit. first_changed_move reports where their actions first differ. '
            'Inspect "color-choice" in place of the action number to compare both verified views immediately before '
            'that decision and their next_move. A measurement receives two samples labeled original and swapped. '
            'When clears fall, test a rule using shape, relative color '
            'or response to an action. Compare with_workers and original for the effect of allowing delegation '
            'on this draw at the same move limit and original colors. Count hires after the last clear when '
            'deciding what your next worker should investigate. These matched practice trials are separate from promotion. '
            'Wrap any action as (with-training-note "topic" "finding" action) to send your next Articoder '
            'instance a finding, a hypothesis to test, or an experiment already tried. A note on an inspection '
            'or probe keeps its result under source_proposal: the measurement value, the probe outcomes, '
            'or a list of observation records. The latest note per topic '
            'survives rounds and restarts. The six most recently updated topics are shown with their incumbent. '
            "Use public features and per-episode memory to adapt. Improve level completion first and then "
            "reduce actions to the same progress, then reduce probe SDK actions and worker calls. On an otherwise "
            "tied game, fewer checked instructions through the move that attained that progress is an improvement. "
            "prior_deployed_levels gives the latest verified training level counts for earlier deployed policies "
            "on this task and starting frame, oldest first; null means no matching receipt. Worker draws can vary. "
            "When levels plateau below completion, investigate the first uncleared level. Test a rule based on "
            "public observations and use the result to change how your harness explores unfamiliar games. "
            "Use actual observations, "
            "with no fixed action traces. Prefer a concise change in each candidate. "
            "Available functions: " + ", ".join(capabilities()) + ".\n\n" + incumbent_context(incumbent, previous)
            + "\n\nTraining evidence (grid_rows spans are [first_y,last_y,row]. An integer row indexes that "
            "episode's row_patterns, a list of hexadecimal pixel strings):\n" + json.dumps(evidence, separators=(",", ":"))
            + "\n\nRecent training challengers:\n" + json.dumps(history, separators=(",", ":"))
        )
        if previous and previous.get("inspections"):
            prompt += "\n\nRequested training observations:\n" + render_inspections(previous["inspections"])
        if previous and previous.get("training_notes"):
            prompt += "\n\nYour earlier training notes:\n" + json.dumps(previous["training_notes"], separators=(",", ":"))
        if previous and previous["error"] is not None:
            label = f" {previous['proposal']}" if previous.get("proposal") else ""
            prompt += f"\n\nPrevious proposal attempt{label}: " + previous["error"]
            if previous["revision"] is not None:
                prompt += ("\nUse the rejected challenger's recorded outcomes to revise your proposal. "
                           "A template edit matches against Incumbent.")
            elif previous["source"]:
                prompt += ("\nRepair this rejected source or start a fresh template edit against Incumbent:\n"
                           + previous["source"])
            else:
                prompt += "\nProvide a concise proposal for this round."
        usage = budget.usage_by_actor()
        prompt += ("\n\nModel usage so far this round: " + json.dumps(usage, separators=(",", ":"))
                   + f"\nThis round has {remaining['input']['tokens-left']} input and "
                   f"{remaining['output']['tokens-left']} output tokens left for evolution and delegated work. "
                   "Each baseline game lists its reported worker tokens where available. Allow for fresh "
                   "confirmation of the incumbent and challenger when planning the next experiment."
                   + confirmation_headroom(remaining, usage, evidence))
        call = budget.call(journal, prompt, "arc-trainer", POLICY)
        if "error" in call:
            raise RuntimeError(call["error"])
        return call["source"]

    return propose


def live_worker(budget):
    from subscription import subscription_client

    provider = None
    provider_lock = Lock()

    def work(view, role, objective, evidence):
        nonlocal provider
        with provider_lock:
            if provider is None:
                provider = subscription_client(prompt_limit=None)
        prompt = (
            "You are an Articoder child instance assigned a subtask within one ARC-AGI-3 episode. "
            "Return one checked (defprog arc-worker [view memory] ...) that performs the assigned task. "
            "Its result goes to the parent, which chooses the appropriate action. Read runtime fields "
            "from the view map, for example (get view \"actions\") or (get view \"grid\"). The `view` "
            "and `memory` arguments are your only data bindings. The runtime view includes grid, frames, "
            "grid_rows, actions, levels, state, width, height, total, workers_left, and probe_steps_left. "
            "Snapshot grid_rows spans are [first-row last-row row]. A row is a hex pixel string or an "
            "index into the snapshot's row_patterns. Runtime grid_rows always contain the hex strings. "
            "(bounds coordinates) returns [left top right bottom], or [] for no points. It also accepts pixel-changes records. "
            f"{REGION_OPERATIONS}{GRAPH_OPERATIONS}"
            "(fuel-left) reads the episode's remaining checked instruction allowance. "
            "(try-worker worker view memory) runs a delegated worker and returns None on a worker runtime error. "
            f"Delegation, probes and skills share the parent episode's budget. {DELEGATION_LIMITS}Call them directly or use "
            "(map-checked callback items) for callbacks that may invoke them. Use defprog, let, if, fn, "
            f"do and vectors. {POLICY_DATA_CONTRACT} Callable capabilities: "
            + ", ".join(policy_capabilities()) + ".\n\n"
            + json.dumps({"role": role, "task": objective, **training_observations({"view": view}),
                          "evidence": evidence}, separators=(",", ":"))
        )
        return budget.call(provider, prompt, "arc-worker", "arc-worker", wait_for_inflight=True)

    return work


def evaluate_saved(path, player, revisions, seeds):
    started = monotonic()
    uri = (path / STORE).resolve().as_uri() + "?mode=ro"
    with closing(sqlite3.connect(uri, uri=True)) as db:
        space = Space(db, policy_capabilities(player.language))
        active = space.active(ROUTE, POLICY)
        if active is None:
            raise ValueError("No deployed Articoder player")
        lineage = space.history(active)
        selected = revisions or [active.id]
        if any(revision not in lineage for revision in selected):
            raise ValueError("Validation accepts revisions from the active player's lineage")
        games = [(game, seed) for game in VALIDATION for seed in seeds]
        reports = []
        sdk_calls = Counter()
        effects = Counter()
        for revision in selected:
            pinned = space.load(revision)
            trials = list(player.trials(pinned, games))
            for trial in trials:
                sdk_calls.update(trial["sdk_calls"])
                effects.update(trial["policy_effects"])
            reports.append({"revision": revision, "trials": trials})
        return {"validation_games": list(VALIDATION), "revisions": reports, "trial_sdk_calls": dict(sdk_calls),
                "policy_effects": dict(effects), "elapsed_seconds": monotonic() - started}


def argument_parser():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("--language", choices=("lisp", "python"), default="lisp")
    parser.add_argument("--state", required=True, type=Path)
    parser.add_argument("--cache", type=Path, default=DEFAULT_CACHE)
    parser.add_argument("--steps", type=int, default=128)
    parser.add_argument("--workers", type=int, default=WORKER_LIMIT)
    parser.add_argument("--game-jobs", type=int, help="concurrent independent episodes (default: five with workers, one without)")
    parser.add_argument("--probe-steps", type=int, default=16)
    parser.add_argument("--fuel", type=int, default=PLAY_FUEL, help="checked instructions per episode")
    parser.add_argument("--input-tokens", type=int, default=INPUT_TOKENS, help="model input allowance per training round or validation run")
    parser.add_argument("--output-tokens", type=int, default=OUTPUT_TOKENS, help="model output allowance per training round or validation run")
    commands = parser.add_subparsers(dest="command", required=True)
    train = commands.add_parser("train")
    train.add_argument("--rounds", type=int, default=1)
    train.add_argument("--max-proposals", type=int, help="maximum trainer turns per round, including diagnostics")
    train.add_argument("--color-check-steps", type=int, default=128,
                       help="moves per worker-free practice color check (default: 128, zero disables)")
    validate = commands.add_parser("validate")
    validate.add_argument("--revision", action="append", default=[])
    validate.add_argument("--seed", action="append", type=int)
    return parser


def main():
    parser = argument_parser()
    args = parser.parse_args()
    if not 1 <= args.steps <= 3000:
        parser.error("--steps must be between 1 and 3000")
    if not 0 <= args.workers <= WORKER_LIMIT or not 0 <= args.probe_steps <= 256:
        parser.error(f"Use 0 to {WORKER_LIMIT} workers and 0 to 256 probe steps per episode")
    if min(args.fuel, args.input_tokens, args.output_tokens) <= 0:
        parser.error("Fuel and token allowances must be positive")
    if args.game_jobs is not None and args.game_jobs < 1:
        parser.error("--game-jobs must be positive")
    jobs = args.game_jobs if args.game_jobs is not None else (len(TRAIN) if args.workers else 1)
    budget = ArcModelBudget(args.input_tokens, args.output_tokens)
    make_worker, make_proposer = live_worker, live_proposer
    if args.language == "python":
        from pyprogp.arc_language import live_worker as make_worker, live_proposer as make_proposer
    with redirect_stdout(sys.stderr):
        worker = make_worker(budget) if args.workers else None
        player = Player(SDKWorlds(args.cache), args.steps, worker, args.workers, args.probe_steps, args.fuel, game_jobs=jobs, language=args.language)
        if args.command == "train":
            if args.rounds < 0:
                parser.error("--rounds must be nonnegative")
            if args.color_check_steps < 0:
                parser.error("--color-check-steps must be nonnegative")
            args.state.mkdir(parents=True, exist_ok=True)
            propose = make_proposer(args.state / "activity.sqlite3", budget, args.workers, args.probe_steps) if args.rounds else None
            with closing(open_store(args.state / STORE)) as db:
                # External trace readers may hold a snapshot throughout a replay.
                db.execute("PRAGMA journal_mode=WAL").fetchone()
                trainer = Trainer(
                    db, player, [(game, 0) for game in TRAIN], [(game, 1) for game in TRAIN], propose,
                    color_check_steps=args.color_check_steps,
                )
                result = trainer.run(args.rounds, budget, attempt_limit=args.max_proposals)
        else:
            result = evaluate_saved(args.state, player, args.revision, args.seed or [2])
    result["game_jobs"] = jobs
    result["model_budget"] = budget.report()
    result["model_usage"] = budget.usage_by_actor()
    print(json.dumps(result, indent=2))
    return 0


if __name__ == "__main__":
    try:
        sys.exit(main())
    except (OSError, ValueError, RuntimeError, sqlite3.Error) as error:
        sys.exit(str(error))
