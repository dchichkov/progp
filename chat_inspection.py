"""Read-only Articoder expressions available during a chat turn."""
import json
import operator
import re
from functools import lru_cache

import hy
from hy.models import Expression, Integer, Symbol

from agent_forms import source_of
from chat_capabilities import capabilities
from board_actions import board_action
from review_board import board, board_page
from coder import coder
from programs import clamp_goal, compile_form, operators
from repo_files import project_root, snapshot
from repo_views import repo_expression
from chat_draft import directory as draft_directory, locked_checkout
from chat_coding import coder_address, draft_checkout, latest_job
from list_forms import arities, list_call
from work import observe, is_work_query


ACTION = re.compile(r"^\s*\(\s*(?:eval|inspect)(?=[\s)])")
TOKEN = re.compile(r'\s+|[()\']|[-+*]|[0-9]{1,30}|[a-z][a-z0-9-]*|"(?:[^"\\\n]|\\["\\])*"')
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


def is_draft_read(source):
    if not ACTION.match(source):
        return False
    try:
        node = read_action(source)
    except ValueError:
        return False
    return (isinstance(node, Expression) and len(node) >= 2
            and node[0] in (Symbol("files"), Symbol("source"), Symbol("changes"), Symbol("diff"))
            and node[-1] in (Symbol("draft"), Symbol("coder-draft")))


def inspect_expression(text, db, thread_id, parent, turn, policy, backend, writable=True):
    @lru_cache(maxsize=1)
    def work_report():
        job = latest_job(thread_id)
        report = {}
        if job:
            request = json.loads((job / "request.json").read_text())
            report = {k: request[k] for k in ("goal", "base", "plan") if k in request}
            report["status"] = "running"
            try:
                report.update(json.loads((job / "run" / "report.json").read_text()))
            except (FileNotFoundError, json.JSONDecodeError):
                pass  # Launching, including workers predating atomic reports.
        return report

    def evaluate(node):
        if isinstance(node, hy.models.String):
            return str(node)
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
            if target == "coder-address":
                name, address = coder_address(thread_id)
                return form("coder-address", name, address)
            if target == "coder":
                return coder.agent_form
            if target == "chat":
                return form("turn", Symbol(turn.name), form("as", turn.actor),
                            form("effect", turn.effect), form("reply-with", turn.pattern))
            if target == "goal":
                return form("goal", "clamp", clamp_goal[hy.models.Keyword("contract")],
                            form("initial", clamp_goal[hy.models.Keyword("initial")]),
                            form("examples", clamp_goal[hy.models.Keyword("examples")]))
        if is_work_query(node):
            report = work_report()
            state = {hy.models.Keyword("report"): report}
            if name in {"todo", "guidelines"}:
                state[hy.models.Keyword("snapshot")] = snapshot(project_root, report.get("base", "HEAD"))
            return observe(node, state)
        if name == "tally":
            return board_action(project_root, backend, turn.actor, node, None)
        if name == "read-since" and len(args) >= 2 and isinstance(args[1], Integer):
            topic, cursor, *filters = args
            parent_id = None
            if filters and isinstance(filters[-1], Expression):
                selector = filters.pop()
                if not (len(selector) == 2 and selector[0] == Symbol("parent")
                        and isinstance(selector[1], hy.models.String)
                        and re.fullmatch(r"[0-9]{1,19}", selector[1])):
                    raise ValueError('Expected a trailing (parent "post-id") with a decimal message ID.')
                parent_id = int(selector[1])
            if filters and not (len(filters) == 1 and isinstance(filters[0], hy.models.String)):
                raise ValueError("Expected at most one search string before the parent selector.")
            needle = str(filters[0]) if filters else None
            return board_page(project_root, backend, turn.actor, topic, int(cursor), needle, parent_id)
        if name in {"revisions", "files", "source", "changes", "diff"}:
            def delegated():
                return draft_checkout(thread_id)
            if args and args[-1] == Symbol("draft") and (draft_directory(thread_id) / "checkout").is_dir():
                with locked_checkout(thread_id) as (checkout, _):
                    return repo_expression(project_root, node, lambda: checkout)
            # Older chats used draft to inspect their delegated job.
            return repo_expression(project_root, node, delegated, delegated)
        if name == "run-clamp" and len(args) == 4:
            params = clamp_goal[hy.models.Keyword("params")]
            run = compile_form(args[0], params)
            return run(dict(zip(params, [evaluate(n) for n in args[1:]])), None)
        if name == "quote" and len(args) == 1:
            return args[0]
        if node[0] in arities:
            return list_call(node[0], [evaluate(n) for n in args])
        if name in MATH and len(args) == 2:
            values = [evaluate(n) for n in args]
            if not all(type(v) is int for v in values):
                raise ValueError("Arithmetic requires integers.")
            return MATH[name](*values)
        raise ValueError("Unknown inspection form or wrong arguments. See (inspect harness).")

    result = source_of(hy.as_model(evaluate(read_action(text))))
    if len(result.encode()) > 8192:
        raise ValueError("Inspection result exceeds 8 KiB. Request a smaller range.")
    return result
