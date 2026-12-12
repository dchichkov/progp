"""Stateful, checked Python turns for people and model callers."""

import ast
import operator
from contextlib import closing, contextmanager
from reprlib import recursive_repr

import hy
from hy.models import Expression, Integer, Keyword, List, String, Symbol

import proc
from agent_forms import Agent, checked_source, compile_agent
from prog_eval import _Closure, _binding_spelling, _check_tree, _with_process_driver, compile_prog
from prog_library import data, library
from prog_store import Revision, Space
from releases import open_store

from .syntax import (_definition, _expr, _form, _name, _parse, _symbol, _tag,
                     capability_names, expression, python_source)


def _capture(form, bindings, bound):
    """Close over prior REPL values. Stored calls pin the referenced revision."""
    if isinstance(form, Symbol):
        name = str(form)
        if name in bound or name not in bindings:
            return form
        value = bindings[name]
        if isinstance(value, Revision):
            if "stored-revision" in bound:
                raise ValueError("A local stored_revision binding shadows the revision resolver")
            return _form("stored-revision", String(value.id))
        if type(value) in (type(None), int, bool, str):
            return hy.as_model(value)
        raise ValueError(f"Pass {_name(form)} as a parameter to this stored definition")
    if isinstance(form, List):
        return List(_capture(item, bindings, bound) for item in form)
    if not isinstance(form, Expression) or not form or _tag(form) == "quote":
        return form
    tag = _tag(form)
    if tag == "fn" and len(form) >= 3 and isinstance(form[1], List):
        inner = bound.union(map(str, form[1]))
        return _form(tag, form[1], *(_capture(x, bindings, inner) for x in form[2:]))
    if tag == "let" and len(form) >= 3 and isinstance(form[1], List) and len(form[1]) % 2 == 0:
        inner = set(bound)
        pairs = []
        for name, init in zip(form[1][::2], form[1][1::2]):
            pairs.extend((name, _capture(init, bindings, inner)))
            inner.add(str(name))
        return _form(tag, List(pairs), *(_capture(x, bindings, inner) for x in form[2:]))
    return Expression(_capture(item, bindings, bound) for item in form)


@recursive_repr()
def display(value):
    """Render turn results without exposing the underlying reader or VM objects."""
    if isinstance(value, Revision):
        return f"<program {_name(Symbol(value.program))} {value.id[:12]}>"
    if isinstance(value, Agent):
        return f"<agent {_name(value.agent_form[1])}>"
    if isinstance(value, (Expression, List, Symbol, String, Integer)):
        return "quote(" + python_source(value) + ")"
    if isinstance(value, list):
        return "[" + ", ".join(map(display, value)) + "]"
    if isinstance(value, tuple):
        items = ", ".join(map(display, value))
        return "(" + items + ("," if len(value) == 1 else "") + ")"
    if isinstance(value, dict):
        return "{" + ", ".join(f"{display(k)}: {display(v)}" for k, v in value.items()) + "}"
    if isinstance(value, Keyword):
        return repr(value.name)
    if type(value) in (type(None), bool, int, float, str):
        return repr(value)
    if type(value) is _Closure:
        return python_source(value.form)
    return f"<{type(value).__name__.lstrip('_')}>"


def _reply(process, ticket, value):
    # Park the REPL expression while the owner thread resumes the child VM.
    reply = getattr(proc, hy.mangle("reply!"))
    return _with_process_driver(lambda: reply(process, ticket, value))


class Session:
    """One authoring session with its own names and an owner-thread revision store."""

    def __init__(self, db, caps, fuel=4096):
        self._bindings = {}
        self._fuel = fuel
        self._caps = {
            **data, ">": operator.gt, "<=": operator.le, ">=": operator.ge, "!=": operator.ne,
            "pmap": self._map, "policy": self._policy,
            "help": self._help, "source": python_source, "edit": self._edit, "diff": self._diff,
            "fork": lambda rev, n: self.space.fork(rev, n),
            "merge": lambda left, right: self.space.merge(left, right),
            "history": lambda rev: self.space.history(rev), "version": lambda rev: rev.id,
            "load": lambda ident: self.space.load(ident),
            "launch": proc.launch, "observe": proc.observe, "reply": _reply,
            "result": proc.result, **caps,
        }
        if "stored-revision" in self._caps:
            raise ValueError("stored_revision is reserved for references in this authoring session")
        self.space = Space(db, self._caps, fuel)
        self._store_map = self.space.operations()["pmap"]

    def _help(self):
        names = sorted(_name(Symbol(k)) if k[0].isalpha() else k for k in self._caps)
        return ("Enter a Python def, assignment, or expression. quote(expr) keeps code inert.\n"
                "Available operations and values: " + ", ".join(names))

    def _map(self, work, values):
        return self._store_map(work, values)

    def _policy(self, name):
        return self.space.commit(library(name, self._caps).form)

    def _edit(self, rev, *args):
        def operand(value):
            if type(value) is str:
                return expression(value)
            form = hy.as_model(value)
            _check_tree(form)
            return form

        if len(args) == 2:
            old, new = map(operand, args)
            return self.space.edit(rev, _form("template-edit", old, new))
        if len(args) == 3:
            path, old, new = args
            return self.space.edit(rev, path, operand(old), operand(new))
        raise TypeError("Use edit(revision, old, new) or edit(revision, path, old, new)")

    def _diff(self, left, right):
        return [{"path": row[Keyword("path")], "before": python_source(row[Keyword("before")]),
                 "after": python_source(row[Keyword("after")])} for row in self.space.diff(left, right)]

    def submit(self, source):
        """Run one Python definition, name assignment or expression. Return its value."""
        module = _parse(source, "exec")
        if len(module.body) != 1:
            raise ValueError("Submit one Python expression, assignment or definition per turn")
        stmt = module.body[0]
        if isinstance(stmt, ast.FunctionDef):
            form = _definition(module)
            name = str(form[1])
            if not _binding_spelling(name) or name == "stored-revision":
                raise ValueError("Reserved REPL definition name")
            if _tag(form) == "defagent":
                checked_source(form)
                value = compile_agent(form)
            else:
                bound = {name, *map(str, form[2])}
                closed = Expression([*form[:3], *(_capture(f, self._bindings, bound) for f in form[3:])])
                parent = self._bindings.get(name)
                if not isinstance(parent, Revision) or parent.program != name:
                    parent = None
                value = self.space.commit(closed, parent)
        else:
            name = None
            if isinstance(stmt, ast.Assign) and len(stmt.targets) == 1 and isinstance(stmt.targets[0], ast.Name):
                name = str(_symbol(stmt.targets[0].id))
                if not _binding_spelling(name) or name == "stored-revision":
                    raise ValueError("Reserved REPL binding name")
            elif not isinstance(stmt, ast.Expr):
                raise ValueError("Submit a Python expression, a single name assignment, or a def")
            form = _expr(stmt.value)
            _check_tree(form)
            # Avoid granting an accidental recursive name to a top-level expression.
            caps = self._caps | self._bindings
            entry = "repl-turn"
            used = {str(_symbol(n.id)) for n in ast.walk(stmt.value) if isinstance(n, ast.Name)}
            while entry in caps or entry in used:
                entry += "-"
            value = compile_prog(_form("defprog", Symbol(entry), List(), form), caps, fuel=self._fuel,
                                 resolve_revision=self.space.load)()
        if name is not None:
            self._bindings[name] = value
        return value

    def turn(self, source):
        """Text-in/text-out entry for an interactive model or the command-line REPL."""
        value = self.submit(source)
        return value if type(value) is str and "\n" in value else display(value)


@contextmanager
def open_session(path=":memory:", *, caps=None, fuel=4096):
    """Open an authoring REPL with revision operations and the given program capabilities."""
    with closing(open_store(str(path))) as db:
        yield Session(db, {} if caps is None else capability_names(caps), fuel)
