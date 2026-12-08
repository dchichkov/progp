"""Attribute checked instructions to a program’s outer let bindings during a replay or trial."""

from collections import Counter
from copy import copy
from functools import partial

from hy.models import Expression, Symbol
from prog_eval import fuel_left


class _MeasuredInstruction:
    def __init__(self, instruction, visit):
        self.instruction = instruction
        self.visit = visit

    def __iter__(self):
        # The evaluator has charged this instruction when it unpacks the pair.
        self.visit()
        return iter(self.instruction)


def profile_outer_bindings(program, observers=None):
    """Return a private checked runner and cumulative inclusive instruction counts."""
    form = program.form
    counts = Counter()
    outer = len(form) == 4 and isinstance(form[3], Expression) and form[3][0] == Symbol("let")
    names = list(map(str, form[3][1][::2])) if outer else []
    if observers and (missing := [name for name in observers if name not in names]):
        raise ValueError("Unknown outer let bindings: " + ", ".join(missing))
    code = list(program._code)
    if not names or code[-2:] != [("unbind", len(names)), ("return", None)]:
        return program, counts

    # Nested lets close their own binds. Both arms of a compiled branch balance
    # independently, and a function literal has a separate instruction buffer.
    bindings = []
    for pc, (op, operand) in enumerate(code[:-2]):
        if op == "bind":
            bindings.append((pc, operand))
        elif op == "unbind" and operand:
            del bindings[-operand:]
    if [name for _, name in bindings] != names:
        return program, counts

    depth = 0
    remaining = 0

    def enter():
        nonlocal depth, remaining
        if depth == 0:
            remaining = fuel_left() + 1
        depth += 1

    def charge(name):
        nonlocal remaining
        if depth == 1:
            current = fuel_left()
            counts[name] += remaining - current
            remaining = current

    def leave():
        nonlocal depth
        charge("(body)")
        depth -= 1

    def observe(name, value):
        charge(name)
        if depth == 1:
            observers[name](value)

    code[0] = _MeasuredInstruction(code[0], enter)
    for pc, name in bindings:
        if observers and name in observers:
            code[pc] = ("observe-bind", partial(observe, name))
        else:
            code[pc] = _MeasuredInstruction(code[pc], partial(charge, name))
    code[-1] = _MeasuredInstruction(code[-1], leave)
    runner = copy(program)
    runner._code = tuple(code)
    return runner, counts
