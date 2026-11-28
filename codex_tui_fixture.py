# /// script
# requires-python = ">=3.10"
# dependencies = ["websockets>=15,<17", "hy==1.3.1"]
# ///
"""Run the Articoder clamp repair in the Codex terminal UI, offline or with a ChatGPT subscription."""
import argparse
import json
import os
from pathlib import Path
import sqlite3
import subprocess
import sys
import tempfile
import threading
import time
import uuid

from operator_bridge import operator_turn

from websockets.sync.server import unix_serve


ROOT = Path(__file__).resolve().parent
MODEL = "articoder-clamp"
GOAL = "Repair the clamp fixture"


def new_id():
    return str(uuid.uuid4())


def run_goal(parts, subscription):
    goal = " ".join(part.get("text", "") for part in parts).strip()
    if goal.casefold().rstrip(".") not in {GOAL.casefold(), "clamp"}:
        return f'This demo accepts one goal. Type "{GOAL}".'
    hy = Path(sys.executable).with_name("hy")
    command = [str(hy) if hy.is_file() else "hy", "coder.hy"]
    if not subscription:
        command.append("--fixture")
    run = subprocess.run(command, cwd=ROOT, text=True,
                         capture_output=True, timeout=360 if subscription else 30)
    if run.returncode:
        raise RuntimeError(run.stderr.strip() or "Articoder exited without a result.")
    return "Articoder ran the clamp repair.\n\n```text\n" + run.stdout.rstrip() + "\n```"


def serve_session(socket, session_dir, subscription, mail_dir):
    thread_id = new_id()
    thread = dict(id=thread_id, sessionId=thread_id, projectId=None, cliVersion="fixture",
                  cwd=str(ROOT), modelProvider="articoder", preview=GOAL, name="Articoder clamp", ephemeral=True,
                  source="cli", status={"type": "idle"}, turns=[],
                  createdAt=int(time.time()), updatedAt=int(time.time()))
    settings = dict(thread=thread, cwd=str(ROOT), model=MODEL, modelProvider="articoder",
                    approvalPolicy="on-request", approvalsReviewer="user", sandbox={"type": "readOnly"})
    model = dict(id=MODEL, model=MODEL, displayName="Articoder · ChatGPT plan" if subscription else "Articoder clamp fixture",
                 description=GOAL, hidden=False, isDefault=True, defaultReasoningEffort="low",
                 supportedReasoningEfforts=[{"reasoningEffort": "low", "description": "Articoder clamp repair"}])
    started = False
    replies = {
        "initialize": dict(codexHome=str(session_dir), platformFamily="unix",
                           platformOs="macos" if os.uname().sysname == "Darwin" else "linux", userAgent="articoder-fixture/1"),
        "config/read": {"config": {}, "origins": {}},
        "configRequirements/read": {"requirements": None},
        "account/read": {"account": None, "requiresOpenaiAuth": False},
        "model/list": {"data": [model]},
        "thread/list": {"data": []},
        "hooks/list": {"data": [{"cwd": str(ROOT), "errors": [], "hooks": [], "warnings": []}]},
        "thread/loaded/list": {"data": []},
        "plugin/installed": {"marketplaces": []},
        "mcpServerStatus/list": {"data": []},
        "skills/list": {"data": [{"cwd": str(ROOT), "skills": [], "errors": []}]},
        "account/rateLimits/read": {"rateLimits": {}},
        "collaborationMode/list": {"data": []},
        "plugin/list": {"marketplaces": [], "marketplaceLoadErrors": []},
        "thread/start": settings,
        "thread/read": {"thread": thread},
    }

    def send(message):
        socket.send(json.dumps(message))

    def notify(method, **params):
        send({"method": method, "params": params, "emittedAtMs": time.time_ns() // 1000000})

    def run_turn(request_id, params, context):
        turn_id = context["turnId"]
        turn = dict(id=turn_id, rootTurnId=turn_id, status="inProgress", items=[],
                    itemsView="notLoaded", startedAt=int(time.time()))
        send({"id": request_id, "result": {"turn": turn}})
        thread["status"] = {"type": "active", "activeFlags": []}
        notify("thread/status/changed", threadId=thread_id, status=thread["status"])
        notify("turn/started", threadId=thread_id, turn=turn)
        user = dict(type="userMessage", id=new_id(), content=params["input"],
                    clientId=params.get("clientUserMessageId"))
        agent = dict(type="agentMessage", id=new_id(), text="")
        notify("item/started", **context, item=user, startedAtMs=time.time_ns() // 1000000)
        notify("item/completed", **context, item=user, completedAtMs=time.time_ns() // 1000000)
        notify("item/started", **context, item=agent, startedAtMs=time.time_ns() // 1000000)
        try:
            text = " ".join(part.get("text", "") for part in params["input"]).strip()
            if text.startswith("("):
                notice = yield from operator_turn(text, mail_dir, ROOT, turn_id)
                agent["text"] = f"```lisp\n{notice}\n```"
            else:
                agent["text"] = run_goal(params["input"], subscription)
            turn["status"] = "completed"
        except InterruptedError:
            turn["status"] = "interrupted"
            agent["text"] = "Operator request cancelled."
        except (OSError, ValueError, sqlite3.Error, subprocess.SubprocessError, RuntimeError) as error:
            turn.update(status="failed", error={"message": str(error)})
            agent["text"] = f"Articoder turn failed: {error}"
        notify("item/agentMessage/delta", **context, itemId=agent["id"], delta=agent["text"])
        notify("item/completed", **context, item=agent, completedAtMs=time.time_ns() // 1000000)
        turn["completedAt"] = int(time.time())
        thread["turns"].append(dict(turn, items=[user, agent], itemsView="full"))
        thread["status"] = {"type": "idle"}
        notify("thread/status/changed", threadId=thread_id, status=thread["status"])
        notify("turn/completed", threadId=thread_id, turn=turn)

    pending = None

    def advance(generator, context, answer=None, error=None):
        try:
            method, params = generator.throw(error) if error else generator.send(answer)
        except StopIteration:
            return None
        rpc_id = new_id()
        send({"id": rpc_id, "method": method, "params": {
            **context, "itemId": new_id(), **params,
        }})
        return rpc_id, generator, context

    try:
        for message in socket:
            request = json.loads(message)
            if "id" not in request:
                continue
            request_id = request["id"]
            method = request.get("method")
            params = request.get("params") or {}
            if method is None:
                if pending and request_id == pending[0]:
                    _, generator, context = pending
                    notify("serverRequest/resolved", threadId=thread_id, requestId=request_id)
                    result = request.get("result")
                    error = None if isinstance(result, dict) and "error" not in request else InterruptedError()
                    pending = advance(generator, context, result, error)
                continue
            if method == "turn/interrupt" and pending and all(
                params.get(k) == v for k, v in pending[2].items()
            ):
                rpc_id, generator, context = pending
                send({"id": request_id, "result": {}})
                notify("serverRequest/resolved", threadId=thread_id, requestId=rpc_id)
                pending = advance(generator, context, error=InterruptedError())
            elif method == "turn/start" and params.get("threadId") == thread_id:
                if pending:
                    send({"id": request_id, "error": {"code": -32602, "message": "An operator reply is pending."}})
                    continue
                context = dict(threadId=thread_id, turnId=new_id())
                pending = advance(run_turn(request_id, params, context), context)
            elif method == "thread/start" and started:
                send({"id": request_id, "error": {"code": -32602, "message": "Demo supports one thread."}})
            elif method in replies:
                send({"id": request_id, "result": replies[method]})
                if method == "thread/start":
                    started = True
                    notify("thread/started", thread=thread)
            else:
                send({"id": request_id, "error": {"code": -32601, "message": f"Fixture does not implement {method}"}})
    finally:
        if pending:
            pending[1].close()


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    mode = parser.add_mutually_exclusive_group()
    mode.add_argument("--subscription", dest="subscription", action="store_true",
                      help="use the Codex CLI ChatGPT sign-in (default)")
    mode.add_argument("--fixture", dest="subscription", action="store_false", help="use the offline repair")
    parser.add_argument("--goal", default=GOAL, help="initial clamp goal or symbolic operator request")
    parser.add_argument("--mail-dir", type=Path, help="retain operator mail and approved review receipts here")
    parser.set_defaults(subscription=True)
    args = parser.parse_args()
    with tempfile.TemporaryDirectory(prefix="arti-", dir="/tmp") as session:
        path = str(Path(session) / "rpc.sock")
        mail_dir = (args.mail_dir or Path(session) / "mail").resolve()
        with unix_serve(lambda socket: serve_session(socket, session, args.subscription, mail_dir), path=path) as server:
            worker = threading.Thread(target=server.serve_forever, daemon=True)
            worker.start()
            try:
                return subprocess.call(["codex", "-c", "check_for_update_on_startup=false", "--remote", "unix://" + path, args.goal],
                                       cwd=ROOT, env={**os.environ, "CODEX_HOME": session})
            finally:
                server.shutdown()
                worker.join()


if __name__ == "__main__":
    raise SystemExit(main())
