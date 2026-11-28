# /// script
# requires-python = ">=3.10"
# dependencies = ["websockets>=15,<17"]
# ///
"""Run the Articoder clamp repair in the Codex terminal UI, offline or with a ChatGPT subscription."""
import argparse
import json
import os
from pathlib import Path
import subprocess
import sys
import tempfile
import threading
import time
import uuid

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


def serve_session(socket, session_dir, subscription):
    thread_id = new_id()
    thread = dict(id=thread_id, sessionId=thread_id, projectId=None, cliVersion="fixture",
                  cwd=str(ROOT), modelProvider="articoder", preview=GOAL, name="Articoder clamp", ephemeral=True,
                  source="cli", status={"type": "idle"}, turns=[],
                  createdAt=int(time.time()), updatedAt=int(time.time()))
    settings = dict(thread=thread, cwd=str(ROOT), model=MODEL, modelProvider="articoder",
                    approvalPolicy="never", approvalsReviewer="user", sandbox={"type": "readOnly"})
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

    for message in socket:
        request = json.loads(message)
        if "id" not in request:
            continue
        request_id, method = request["id"], request["method"]
        params = request.get("params") or {}
        if method == "turn/start" and params.get("threadId") == thread_id:
            turn_id = new_id()
            turn = dict(id=turn_id, rootTurnId=turn_id, status="inProgress", items=[],
                        itemsView="notLoaded", startedAt=int(time.time()))
            send({"id": request_id, "result": {"turn": turn}})
            thread["status"] = {"type": "active", "activeFlags": []}
            notify("thread/status/changed", threadId=thread_id, status=thread["status"])
            notify("turn/started", threadId=thread_id, turn=turn)
            context = dict(threadId=thread_id, turnId=turn["id"])
            user = dict(type="userMessage", id=new_id(), content=params["input"],
                        clientId=params.get("clientUserMessageId"))
            agent = dict(type="agentMessage", id=new_id(), text="")
            notify("item/started", **context, item=user, startedAtMs=time.time_ns() // 1000000)
            notify("item/completed", **context, item=user, completedAtMs=time.time_ns() // 1000000)
            notify("item/started", **context, item=agent, startedAtMs=time.time_ns() // 1000000)
            try:
                agent["text"] = run_goal(params["input"], subscription)
                turn["status"] = "completed"
            except (OSError, subprocess.SubprocessError, RuntimeError) as error:
                turn.update(status="failed", error={"message": str(error)})
                agent["text"] = f"Articoder repair failed: {error}"
            notify("item/agentMessage/delta", **context, itemId=agent["id"], delta=agent["text"])
            notify("item/completed", **context, item=agent, completedAtMs=time.time_ns() // 1000000)
            turn["completedAt"] = int(time.time())
            thread["turns"].append(dict(turn, items=[user, agent], itemsView="full"))
            thread["status"] = {"type": "idle"}
            notify("thread/status/changed", threadId=thread_id, status=thread["status"])
            notify("turn/completed", threadId=thread_id, turn=turn)
        elif method == "thread/start" and started:
            send({"id": request_id, "error": {"code": -32602, "message": "Demo supports one thread."}})
        elif method in replies:
            send({"id": request_id, "result": replies[method]})
            if method == "thread/start":
                started = True
                notify("thread/started", thread=thread)
        else:
            send({"id": request_id, "error": {"code": -32601, "message": f"Fixture does not implement {method}"}})


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    mode = parser.add_mutually_exclusive_group()
    mode.add_argument("--subscription", dest="subscription", action="store_true",
                      help="use the Codex CLI ChatGPT sign-in (default)")
    mode.add_argument("--fixture", dest="subscription", action="store_false", help="use the offline repair")
    parser.set_defaults(subscription=True)
    args = parser.parse_args()
    with tempfile.TemporaryDirectory(prefix="arti-", dir="/tmp") as session:
        path = str(Path(session) / "rpc.sock")
        with unix_serve(lambda socket: serve_session(socket, session, args.subscription), path=path) as server:
            worker = threading.Thread(target=server.serve_forever, daemon=True)
            worker.start()
            try:
                return subprocess.call(["codex", "-c", "check_for_update_on_startup=false", "--remote", "unix://" + path, GOAL],
                                       cwd=ROOT, env={**os.environ, "CODEX_HOME": session})
            finally:
                server.shutdown()
                worker.join()


if __name__ == "__main__":
    raise SystemExit(main())
