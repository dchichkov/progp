"""Read-only Articoder expressions available during a chat turn."""
import operator
import re

import hy
from hy.models import Expression, Integer, Symbol

from agent_forms import source_of
from chat_capabilities import capabilities
from review_board import board, board_page
from coder import coder
from programs import clamp_goal, compile_form, operators
from repo_files import project_root
from repo_views import repo_expression
from chat_coding import draft_checkout


ACTION = re.compile(r"^\s*\(\s*(?:eval|inspect)(?=[\s)])")
TOKEN = re.compile(r'\s+|[()]|[-+*]|[0-9]{1,30}|[a-z][a-z0-9-]*|"(?:[^"\\\n]|\\["\\])*"')
MATH = {**{str(k): v for k, v in operators.items()}, "+": operator.add, "-": operator.sub, "*": operator.mul}


def form(op, *values):
    return Expression([Symbol(op), *(hy.as_model(v) for v in values)])


def read_action(text):
    if len(text.encode()) > 2048:
        raise ValueError("Inspection expression exceeds 2 KiB.")
    pos = depth = count = 0
    while pos < len(text):
        token = TOKEN.match(text, pos)
        if token is None:
            raise ValueError("Invalid token in inspection expression.")
        value = token[0]
        depth += (value == "(") - (value == ")")
        count += 1
        if not 0 <= depth <= 20 or count > 160:
            raise ValueError("Inspection expression is too complex.")
        pos = token.end()
    try:
        nodes = list(hy.read_many(text))
    except (ValueError, hy.errors.HySyntaxError) as error:
        raise ValueError("Invalid inspection expression.") from error
    if depth or len(nodes) != 1 or not isinstance(nodes[0], Expression) or len(nodes[0]) != 2:
        raise ValueError("Expected (eval expression) or (inspect target).")
    node = nodes[0]
    if node[0] == Symbol("eval"):
        return node[1]
    if node[0] == Symbol("inspect"):
        return node
    raise ValueError("Unknown inspection action.")


def inspect_expression(text, db, thread_id, parent, turn, policy, backend, writable=True):
    def evaluate(node):
        if isinstance(node, Integer):
            return int(node)
        if not isinstance(node, Expression) or not node or not isinstance(node[0], Symbol):
            raise ValueError("Expected an integer or a supported Articoder expression.")
        name, args = str(node[0]), node[1:]
        if name == "inspect" and len(args) == 1 and isinstance(args[0], Symbol):
            target = str(args[0])
            if target == "harness":
                menu = capabilities(writable)
                # Older clients also consume the flat inspection and coding lists.
                forms = [source_of(item[1] if item[0] == Symbol("eval") else item)
                         for group in menu[1:-1] for item in group[1:]]
                return form("harness", form("agent", turn.actor), form("backend", backend),
                            form("model", policy["model"]), menu, form("forms", forms),
                            form("coding-actions", *(source_of(item[1][1] if item[0] == Symbol("project-plans") else item)
                                                     for item in menu[-1][1:])))
            if target == "board":
                return board_page(project_root, backend, turn.actor, board)
            if target == "thread":
                count, = db.execute("SELECT count(*) FROM messages WHERE id<=?", (parent,)).fetchone()
                return form("thread", form("id", thread_id), form("message", parent), form("messages", count))
            if target == "coder":
                return coder.agent_form
            if target == "chat":
                return form("turn", Symbol(turn.name), form("as", turn.actor),
                            form("effect", turn.effect), form("reply-with", turn.pattern))
            if target == "goal":
                return form("goal", "clamp", clamp_goal[hy.models.Keyword("contract")],
                            form("initial", clamp_goal[hy.models.Keyword("initial")]),
                            form("examples", clamp_goal[hy.models.Keyword("examples")]))
        if name == "read-since" and len(args) == 2 and isinstance(args[1], Integer):
            return board_page(project_root, backend, turn.actor, args[0], int(args[1]))
        if name in {"revisions", "files", "source", "changes", "diff"}:
            return repo_expression(project_root, node, lambda: draft_checkout(thread_id))
        if name == "run-clamp" and len(args) == 4:
            params = clamp_goal[hy.models.Keyword("params")]
            run = compile_form(args[0], params)
            return run(dict(zip(params, [evaluate(n) for n in args[1:]])), None)
        if name == "list":
            return [evaluate(n) for n in args]
        if name in MATH and len(args) == 2:
            values = [evaluate(n) for n in args]
            if not all(type(v) is int for v in values):
                raise ValueError("Arithmetic requires integers.")
            return MATH[name](*values)
        raise ValueError("Unknown inspection form or wrong arguments. See (inspect harness).")

    result = source_of(hy.as_model(evaluate(read_action(text))))
    if len(result.encode()) > 8192:
        raise ValueError("Inspection result exceeds 8 KiB. Request a smaller source excerpt.")
    return result
