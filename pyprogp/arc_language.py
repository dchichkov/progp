"""Python authoring for ARC policies, training requests and delegated workers."""

import ast
import json
from pathlib import Path
from threading import Lock

import hy
from hy.models import Expression, List, String, Symbol

from prog_eval import _check_tree, read_form
from .syntax import _expr, _form, _name, _parse, _symbol, _tag, definition, python_source

INSTRUCTIONS = Path(__file__).with_name("arc-instructions.txt")
GUIDE = """Write checked Python. Use positional calls, local assignments, local defs, lambdas,
returning if/else, indexing, lists, integer math, and comparisons. Use nested if for
short circuiting. Memory maps use lookup(table, key, default) and put(table, key, value).
map and filter take pure callbacks. Use map_checked for callbacks that probe or delegate.
delegate([[role, task, evidence]]) returns checked workers in order. try_worker(worker,
view, memory) returns None on a worker error. remember_skill and skill retain workers.
probe(moves) returns successor views from a replay. fuel_left() reports checked instructions.
View fields include state, levels, total, actions, grid, frames, grid_rows, width, height,
workers_left and probe_steps_left. Pixel coordinates are [x, y], and grid[y][x] is the color.
Use public observations and episode memory. Return Python source without Markdown."""


def training_source(source):
    """Lower one trainer reply to the existing persistent action format and validators."""
    module = _parse(source, "exec")
    if len(module.body) != 1:
        raise ValueError("Return one Python definition or training expression")
    statement = module.body[0]
    if isinstance(statement, ast.FunctionDef):
        form = definition(source)
    elif isinstance(statement, ast.Expr):
        def expand(node):
            if isinstance(node, (Expression, List)):
                if _tag(node) == "checked" and len(node) == 2 and isinstance(node[1], String):
                    return definition(str(node[1]))
                if _tag(node) == "capture" and len(node) == 2 and isinstance(node[1], String):
                    return _form("?", _symbol(str(node[1])))
                return type(node)(expand(item) for item in node)
            return node

        form = expand(_expr(statement.value))
    else:
        raise ValueError("Return a Python def, diagnostic call, edit or finish_round()")
    _check_tree(form)
    return hy.repr(form).removeprefix("'")


_SOURCE_FIELDS = {"source", "source_prefix", "template_edit_against_incumbent", "before", "after",
                  "inspect", "submit"}


def python_feedback(value, field=None):
    """Translate persisted source fields while preserving observed game and worker data."""
    if isinstance(value, dict):
        return {k: python_feedback(v, k) for k, v in value.items()}
    if isinstance(value, list):
        return [python_feedback(v, field) for v in value]
    if field in _SOURCE_FIELDS and isinstance(value, str) and value.lstrip().startswith("("):
        try:
            return python_source(read_form(value))
        except (ValueError, SyntaxError):
            return "[Incomplete stored source excerpt]"
    return value


def capability_list():
    from arc_selfplay import policy_capabilities
    return ", ".join(_name(Symbol(n)) if n[0].isalpha() and n != "not" else n
                     for n in policy_capabilities("python"))


def live_worker(budget):
    from arc_selfplay import DELEGATION_LIMITS, training_observations
    from subscription import subscription_client
    provider = None
    lock = Lock()

    def work(view, role, objective, evidence):
        nonlocal provider
        with lock:
            if provider is None:
                provider = subscription_client(prompt_limit=None, instructions=INSTRUCTIONS)
        # Preserve the original request for pairing and receipts. Translate legacy wording
        # at the presentation boundary of the trained policy's visual-solver assignment.
        objective = objective.replace("one complete checked defprog", "one complete checked Python def")
        objective = objective.replace("whole-grid Lisp scans", "whole-grid loops")
        prompt = ("Return one def arc_worker(view, memory) that performs the assigned task. "
                  "Its result goes to the parent policy. " + DELEGATION_LIMITS + GUIDE
                  + "\nCapabilities: " + capability_list() + "\n"
                  + json.dumps({"role": role, "task": objective, **training_observations({"view": view}),
                                "evidence": evidence}, separators=(",", ":")))
        return budget.call(provider, prompt, "arc-worker", "arc-worker", wait_for_inflight=True)

    return work


def live_proposer(path, budget, worker_limit, probe_limit):
    from arc_selfplay import (TRAINER_REQUEST_TIMEOUT, challenger_context, confirmation_headroom,
                              outer_policy_bindings, training_evidence)
    from audit import Journal
    from subscription import subscription_client

    provider = subscription_client(prompt_limit=None, request_timeout=TRAINER_REQUEST_TIMEOUT,
                                   instructions=INSTRUCTIONS)
    journal = Journal(provider, path, "subscription")

    def propose(incumbent, rows, history, previous):
        previous = previous or {}
        evidence = training_evidence(rows, previous.get("inspection_task"))
        remaining, usage = budget.report(), budget.usage_by_actor()
        source = python_source(incumbent)
        selected = previous.get("incumbent_bindings")
        if (len(source) >= 8192 and selected != [] and not previous.get("error")
                and (selected or previous.get("diagnostic_streak", 0) >= 2)):
            bindings = outer_policy_bindings(incumbent)
            if bindings:
                source = "Available bindings: " + ", ".join(name for name, _ in bindings)
                for name, value in bindings:
                    if selected and name in selected:
                        source += f"\n{name} = {python_source(value)}"
        context = {key: value for key, value in previous.items() if key != "revision"}
        prompt = (
            "Evolve the ARC policy using training games only. A separate evaluator tests held-out games. "
            "Improve wins and verified level clears, then live moves, probe costs, worker calls and "
            "checked instructions to the last clear. Return def arc_policy(view, memory) producing "
            "[move, new_memory] or None to stop. A move is [id] or [6, x, y]. "
            "Alternatively return a Python expression: template_edit(pattern, replacement), "
            "revise_training(base, template_edit(...)), inspect_training('incumbent', game, seed, [steps]), "
            "probe_training('incumbent', game, seed, step, paths), test_workers(...), test_palette(...), "
            "with_training_note(topic, finding, action), submit_training(proposal) or finish_round(). "
            "Use capture('name') inside matching templates. Supply an optional checked analyzer as "
            "checked('def measure(samples): return ...'). inspect_training('incumbent') reads the whole "
            "policy. inspect_training('incumbent', ['name']) reads selected bindings. "
            f"Each episode allows {worker_limit} workers and {probe_limit} probe moves. "
            + GUIDE + "\nCapabilities: " + capability_list() + "\nIncumbent:\n" + source
            + "\nTraining evidence:\n" + json.dumps(python_feedback(evidence), separators=(",", ":"))
            + "\nChallengers:\n" + json.dumps(python_feedback(challenger_context(history, previous)), separators=(",", ":"))
            + "\nPrevious turn:\n" + json.dumps(python_feedback(context), separators=(",", ":"))
            + "\nModel budget:\n" + json.dumps(remaining) + confirmation_headroom(remaining, usage, evidence)
        )
        reply = budget.call(journal, prompt, "arc-trainer", "arc-policy")
        if "error" in reply:
            raise RuntimeError(reply["error"])
        return reply["source"]

    return propose
