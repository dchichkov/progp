# /// script
# requires-python = ">=3.10"
# dependencies = ["websockets>=15,<17", "hy==1.3.1"]
# ///
"""Run the Articoder clamp repair in the Codex terminal UI, offline or with a ChatGPT subscription."""
import argparse
import json
import os
import re
from pathlib import Path
import sqlite3
import subprocess
import sys
import tempfile
import threading
import time
import uuid

from desktop_history import DesktopHistory
from desktop_workspace import DesktopWorkspace
from operator_bridge import operator_turn
from chat_agent import respond
from chat_coding import ACTION as CODING_ACTION, refresh_coding_turn, turn_job
from chat_inspection import ACTION as INSPECTION_ACTION
from activity import Journal
from subscription import subscription_client

from websockets.exceptions import ConnectionClosed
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


def workspace_policy(writable):
    if not writable:
        return {"type": "readOnly", "networkAccess": False}
    return {"type": "workspaceWrite", "writableRoots": [str(ROOT)], "networkAccess": False,
            "excludeTmpdirEnvVar": False, "excludeSlashTmp": False}


def allows_coding(params):
    profile = params.get("permissions")
    if profile is not None:
        return profile in {":workspace", ":danger-full-access"}
    policy = params.get("sandboxPolicy") or params.get("sandbox")
    mode = policy.get("type") if isinstance(policy, dict) else policy
    return mode in (None, "workspaceWrite", "workspace-write", "dangerFullAccess", "danger-full-access")


def serve_session(socket, session_dir, subscription, mail_dir, *, desktop=False):
    workspace = DesktopWorkspace(ROOT, session_dir) if desktop else None
    history = DesktopHistory(session_dir, mail_dir / "chats" if subscription else None, mail_dir / "chats") if desktop else None
    chat_client = None
    model_id = "articoder" if subscription else MODEL
    thread_id = new_id()
    thread = dict(id=thread_id, sessionId=thread_id, projectId=None, cliVersion="fixture",
                  cwd=str(ROOT), modelProvider="articoder", preview=GOAL, name="Articoder" if subscription else "Articoder clamp", ephemeral=True,
                  source="cli", status={"type": "idle"}, turns=[],
                  createdAt=int(time.time()), updatedAt=int(time.time()))
    settings = dict(thread=thread, cwd=str(ROOT), model=model_id, modelProvider="articoder",
                    approvalPolicy="on-request", approvalsReviewer="user", sandbox=workspace_policy(True))
    model = dict(id=model_id, model=model_id, displayName="Articoder · ChatGPT plan" if subscription else "Articoder clamp fixture",
                 description="Inspect working changes, read the project review board, and start tested fixes" if subscription else GOAL, hidden=False, isDefault=True, defaultReasoningEffort="low",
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

    if desktop:
        settings.update(serviceTier=None, disabledPluginIds=[], runtimeWorkspaceRoots=[str(ROOT)], instructionSources=[],
                        activePermissionProfile={"id": ":workspace", "extends": None}, reasoningEffort=None, multiAgentMode="explicitRequestOnly")
        replies.update({
            "getAuthStatus": {"authMethod": None, "authToken": None, "requiresOpenaiAuth": False},
            "threadSection/list": {"data": [], "nextCursor": None},
            "experimentalFeature/list": {"data": [], "nextCursor": None},
            "permissionProfile/list": {"data": [
                {"id": ":workspace", "description": "Inspect and revise Articoder project source", "allowed": True},
                {"id": ":read-only", "description": "Inspect Articoder project source", "allowed": True},
            ], "nextCursor": None},
        })

    def apply_access(params, *, new=False):
        if new or any(params.get(k) is not None for k in ("sandbox", "sandboxPolicy", "permissions")):
            thread["articoderWritable"] = allows_coding(params)
        writable = thread.get("articoderWritable", True)
        settings["sandbox"] = workspace_policy(writable)
        if desktop:
            settings["activePermissionProfile"] = {"id": ":workspace" if writable else ":read-only", "extends": None}

    def send(message):
        socket.send(json.dumps(message))

    def notify(method, **params):
        send({"method": method, "params": params, "emittedAtMs": time.time_ns() // 1000000})

    # A connection subscribes only to jobs whose turns it starts or resumes.
    # The worker and its journal outlive this subscription.
    watching = {}
    watch_lock = threading.Lock()

    def watch_coding(context, turn, job):
        tid = context["turnId"]
        with watch_lock:
            if tid in watching:
                return
            stop = threading.Event()
            watching[tid] = (context["threadId"], stop)

        def follow():
            previous = turn["items"][-1]["text"]
            try:
                while not stop.wait(0.5):
                    done = refresh_coding_turn(turn, job)
                    agent = turn["items"][-1]
                    delta = agent["text"][len(previous):]
                    if delta:
                        notify("item/agentMessage/delta", **context, itemId=agent["id"], delta=delta)
                    previous = agent["text"]
                    if done:
                        notify("item/completed", **context, item=agent, completedAtMs=turn["completedAt"] * 1000)
                        notify("turn/completed", threadId=context["threadId"], turn=turn)
                        with watch_lock:
                            watching.pop(tid, None)
                            others = any(chat == context["threadId"] for chat, _ in watching.values())
                        if not others:
                            notify("thread/status/changed", threadId=context["threadId"], status={"type": "idle"})
                        return
            except (OSError, ConnectionClosed):
                # A reconnect rehydrates the transcript and attaches a new reader.
                return
            finally:
                with watch_lock:
                    watching.pop(tid, None)
        threading.Thread(target=follow, daemon=True).start()

    def run_turn(request_id, params, context):
        nonlocal chat_client
        turn_id = context["turnId"]
        turn = dict(id=turn_id, rootTurnId=turn_id, status="inProgress", items=[],
                    itemsView="notLoaded", startedAt=int(time.time()), completedAt=None, error=None, durationMs=None)
        send({"id": request_id, "result": {"turn": turn}})
        thread["status"] = {"type": "active", "activeFlags": []}
        notify("thread/status/changed", threadId=thread_id, status=thread["status"])
        notify("turn/started", threadId=thread_id, turn=turn)
        user = dict(type="userMessage", id=new_id(), content=params["input"],
                    clientId=params.get("clientUserMessageId"))
        agent = dict(type="agentMessage", id=new_id(), text="", phase="final_answer",
                     memoryCitation=None, moderation=None, delivery=None, questions=None)
        notify("item/started", **context, item=user, startedAtMs=time.time_ns() // 1000000)
        notify("item/completed", **context, item=user, completedAtMs=time.time_ns() // 1000000)
        notify("item/started", **context, item=agent, startedAtMs=time.time_ns() // 1000000)
        try:
            writable = thread.get("articoderWritable", True)
            text = "\n".join(part.get("text", "") for part in params["input"]).strip()
            if any(part.get("type") != "text" for part in params["input"]):
                raise ValueError("Articoder accepts text messages in this chat.")
            if re.match(r"^\(\s*(?:sandbox|review-request|save-review!)(?=[\s)])", text):
                notice = yield from operator_turn(text, mail_dir, ROOT, turn_id)
                agent["text"] = f"```lisp\n{notice}\n```"
            elif INSPECTION_ACTION.match(text) or CODING_ACTION.match(text):
                agent["text"] = respond(None, mail_dir / "chats", thread_id, turn_id, text, thread["turns"],
                                        "subscription" if subscription else "fixture", writable)
            elif subscription and text.casefold().rstrip(".") not in {GOAL.casefold(), "clamp"}:
                if not text:
                    raise ValueError("Send a text message to Articoder.")
                if chat_client is None:
                    chat_client = Journal(subscription_client(), Path(session_dir) / "chat-activity.sqlite3",
                                          "subscription")
                agent["text"] = respond(chat_client, mail_dir / "chats", thread_id, turn_id, text, thread["turns"], writable=writable)
            else:
                agent["text"] = run_goal(params["input"], subscription)
            turn["status"] = "completed"
        except InterruptedError:
            turn["status"] = "interrupted"
            agent["text"] = "Operator request cancelled."
        except (OSError, ValueError, sqlite3.Error, subprocess.SubprocessError, RuntimeError) as error:
            turn.update(status="failed", error={"message": str(error)})
            agent["text"] = f"Articoder turn failed: {error}"
        job = turn_job(mail_dir / "chats", thread_id, turn_id) if turn["status"] == "completed" else None
        if job:
            full = dict(turn, items=[user, agent], itemsView="full")
            receipt = agent["text"]
            finished = refresh_coding_turn(full, job)
            if history:
                # Persist the original mail receipt. History overlays the journal even after disconnection.
                cached = dict(full, items=[user, dict(agent, text=receipt)])
                thread["updatedAt"] = thread["recencyAt"] = int(time.time())
                if not thread["turns"]:
                    thread["preview"] = text[:160]
                history.save(dict(thread, status={"type": "idle"}), cached)
            thread["turns"].append(full)
            notify("item/agentMessage/delta", **context, itemId=agent["id"], delta=agent["text"])
            if finished:
                notify("item/completed", **context, item=agent, completedAtMs=full["completedAt"] * 1000)
                notify("turn/completed", threadId=thread_id, turn=full)
                notify("thread/status/changed", threadId=thread_id, status={"type": "idle"})
            else:
                watch_coding(context, full, job)
            return
        notify("item/agentMessage/delta", **context, itemId=agent["id"], delta=agent["text"])
        notify("item/completed", **context, item=agent, completedAtMs=time.time_ns() // 1000000)
        turn["completedAt"] = int(time.time())
        turn["durationMs"] = (turn["completedAt"] - turn["startedAt"]) * 1000
        completed_turn = dict(turn, items=[user, agent], itemsView="full")
        thread["turns"].append(completed_turn)
        with watch_lock:
            active = any(chat == thread_id for chat, _ in watching.values())
        thread["status"] = {"type": "active", "activeFlags": []} if active else {"type": "idle"}
        if history:
            thread["updatedAt"] = thread["recencyAt"] = turn["completedAt"]
            if len(thread["turns"]) == 1:
                thread["preview"] = text[:160]
            history.save(thread, completed_turn)
        notify("thread/status/changed", threadId=thread_id, status=thread["status"])
        notify("turn/completed", threadId=thread_id, turn=completed_turn if desktop else turn)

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
            if history and method in {"thread/start", "thread/resume", "thread/read", "thread/list",
                                      "thread/turns/list", "thread/items/read", "thread/items/list"}:
                try:
                    ident = params.get("threadId")
                    if method == "thread/start":
                        if pending:
                            raise ValueError("Finish the pending operator request before starting a chat.")
                        cwd = workspace.path(params.get("cwd") or str(ROOT))
                        if not workspace.directory_request("fs/getMetadata", {"path": str(cwd)})["isDirectory"]:
                            raise ValueError("The chat workspace must be a directory.")
                        thread_id = new_id()
                        now = int(time.time())
                        project_id = workspace.project_id if params.get("projectId") == workspace.project_id else None
                        thread.update(id=thread_id, sessionId=thread_id, historyMode="legacy", ephemeral=False,
                                      model=model_id, cwd=str(cwd), projectId=project_id, preview=GOAL,
                                      turns=[], status={"type": "idle"}, createdAt=now, updatedAt=now, recencyAt=None)
                        apply_access(params, new=True)
                        settings.update(cwd=str(cwd), thread=thread)
                        history.save(thread)
                        started = True
                        result = settings
                    elif method == "thread/resume":
                        if pending and ident != thread_id:
                            raise ValueError("Finish the pending operator request before switching chats.")
                        if not pending:
                            thread = history.read(ident, turns=True)
                            thread_id = ident
                            apply_access(params)
                            history.save(thread)
                            settings.update(thread=thread, cwd=thread["cwd"])
                            started = True
                        initial = params.get("initialTurnsPage")
                        result = dict(settings, thread=dict(thread, turns=[]) if params.get("excludeTurns") else thread,
                                      collaborationMode=None, turnsBackwardsCursor=None, itemsBackwardsCursor=None,
                                      initialTurnsPage=history.history_page(ident, initial) if initial is not None else None)
                    elif method == "thread/list":
                        result = history.list(params)
                    elif method == "thread/read":
                        result = {"thread": history.read(ident, turns=bool(params.get("includeTurns"))), "readState": None}
                    else:
                        result = history.history_page(ident, params, items=method.startswith("thread/items/"))
                    send({"id": request_id, "result": result})
                    if method == "thread/start":
                        notify("thread/started", thread=thread)
                    elif method == "thread/resume":
                        for active in thread["turns"]:
                            if active["status"] == "inProgress":
                                job = turn_job(mail_dir / "chats", thread_id, active["id"])
                                if job:
                                    watch_coding(dict(threadId=thread_id, turnId=active["id"]), active, job)
                except (OSError, ValueError, TypeError, KeyError, sqlite3.Error) as error:
                    send({"id": request_id, "error": {"code": -32602, "message": str(error)}})
                continue
            if history and method == "turn/start" and params.get("threadId") != thread_id and not pending:
                try:
                    thread = history.read(params.get("threadId"), turns=True)
                except ValueError as error:
                    send({"id": request_id, "error": {"code": -32602, "message": str(error)}})
                    continue
                thread_id = thread["id"]
                settings.update(thread=thread, cwd=thread["cwd"])
                started = True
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
                apply_access(params)
                context = dict(threadId=thread_id, turnId=new_id())
                pending = advance(run_turn(request_id, params, context), context)
            elif workspace and method == "process/spawn":
                try:
                    events = workspace.path_probe(params)
                except (OSError, ValueError, RuntimeError) as error:
                    send({"id": request_id, "error": {"code": -32602, "message": str(error)}})
                    continue
                send({"id": request_id, "result": {}})
                for event, details in events:
                    notify(event, **details)
            elif workspace and method in {"fs/getMetadata", "fs/readDirectory", "fs/createDirectory",
                                          "project/list", "project/read"}:
                try:
                    if method == "fs/createDirectory" and not thread.get("articoderWritable", True):
                        raise PermissionError("This chat has explicit read-only access.")
                    if method == "project/list":
                        result = {"data": [workspace.project()], "nextCursor": None}
                    elif method == "project/read":
                        if params.get("projectId") != workspace.project_id:
                            raise ValueError("Unknown Articoder project.")
                        result = {"project": workspace.project()}
                    else:
                        result = workspace.directory_request(method, params)
                    send({"id": request_id, "result": result})
                except (OSError, ValueError, RuntimeError) as error:
                    send({"id": request_id, "error": {"code": -32602, "message": str(error)}})
            elif method == "thread/start" and started:
                send({"id": request_id, "error": {"code": -32602, "message": "Demo supports one thread."}})
            elif method in replies:
                if method == "thread/start":
                    apply_access(params, new=True)
                send({"id": request_id, "result": replies[method]})
                if method == "thread/start":
                    started = True
                    notify("thread/started", thread=thread)
            else:
                send({"id": request_id, "error": {"code": -32601, "message": f"Fixture does not implement {method}"}})
    finally:
        with watch_lock:
            for _, stop in watching.values():
                stop.set()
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
    parser.add_argument("--desktop-socket", type=Path, help="serve desktop connections on this private Unix socket")
    parser.add_argument("--desktop-home", type=Path, help="state directory for the desktop adapter")
    parser.set_defaults(subscription=True)
    args = parser.parse_args()
    if bool(args.desktop_socket) != bool(args.desktop_home):
        parser.error("--desktop-socket and --desktop-home must be supplied together")
    if args.desktop_socket:
        os.umask(0o077)
        home = args.desktop_home.resolve()
        home.mkdir(mode=0o700, parents=True, exist_ok=True)
        mail_dir = (args.mail_dir or home / "mail").resolve()
        with unix_serve(lambda ws: serve_session(ws, home, args.subscription, mail_dir, desktop=True),
                        path=str(args.desktop_socket)) as server:
            server.serve_forever()
        return 0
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
