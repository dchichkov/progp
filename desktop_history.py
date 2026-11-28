"""Saved thread metadata and completed Articoder turns for the desktop adapter."""
from contextlib import closing
import json
from pathlib import Path
import sqlite3
import uuid


def page(rows, params, *, key=lambda row: row["id"]):
    limit = params.get("limit")
    if limit is not None and (type(limit) is not int or limit < 1):
        raise ValueError("Expected a positive page limit.")
    cursor = params.get("cursor")
    start = 0
    if cursor is not None:
        anchor = cursor["itemId"] if isinstance(cursor, dict) else cursor
        start = next((i + 1 for i, row in enumerate(rows) if key(row) == anchor), None)
        if start is None:
            raise ValueError("Unknown history cursor.")
    batch = rows[start:start + (limit or len(rows))]
    return dict(data=batch, nextCursor=key(batch[-1]) if start + len(batch) < len(rows) else None,
                backwardsCursor=key(batch[0]) if batch and start else None)


class DesktopHistory:
    def __init__(self, home, chat_mail=None, coding_mail=None):
        self.coding_mail = coding_mail or chat_mail
        self.chat_mail = chat_mail
        self.path = Path(home) / "chat-history.sqlite3"
        with closing(sqlite3.connect(self.path)) as db:
            db.executescript("""
                CREATE TABLE IF NOT EXISTS chats (id TEXT PRIMARY KEY, metadata TEXT NOT NULL);
                CREATE TABLE IF NOT EXISTS turns (id TEXT PRIMARY KEY, chat TEXT NOT NULL, body TEXT NOT NULL);
                CREATE INDEX IF NOT EXISTS turns_by_chat ON turns(chat);
            """)

    def save(self, thread, turn=None):
        metadata = dict(thread, turns=[])
        with closing(sqlite3.connect(self.path)) as db, db:
            db.execute("INSERT OR REPLACE INTO chats VALUES (?, ?)", (thread["id"], json.dumps(metadata)))
            if turn:
                db.execute("INSERT INTO turns VALUES (?, ?, ?)", (turn["id"], thread["id"], json.dumps(turn)))

    def read(self, thread_id, *, turns=False):
        with closing(sqlite3.connect(self.path)) as db:
            row = db.execute("SELECT metadata FROM chats WHERE id=?", (thread_id,)).fetchone()
            if row is None:
                raise ValueError("Unknown Articoder chat.")
            thread = json.loads(row[0])
            if turns:
                thread["turns"] = [json.loads(row[0]) for row in db.execute(
                    "SELECT body FROM turns WHERE chat=? ORDER BY rowid", (thread_id,))]
        if turns and self.chat_mail is not None:
            from chat_agent import mail_exchanges
            cached = {turn["id"]: turn for turn in thread["turns"]}
            for ident, question, answer, started, finished in mail_exchanges(self.chat_mail, thread_id, thread["turns"]):
                turn = cached.get(ident)
                if turn is None:
                    # A reply can be committed to mail just before the desktop socket closes.
                    def item_id(role):
                        return str(uuid.uuid5(uuid.NAMESPACE_URL, f"articoder:{thread_id}/{ident}/{role}"))
                    user = dict(type="userMessage", id=item_id("user"), clientId=None, content=[])
                    agent = dict(type="agentMessage", id=item_id("assistant"), phase="final_answer")
                    turn = dict(id=ident, rootTurnId=ident, status="completed", items=[user, agent],
                                itemsView="full", startedAt=started, completedAt=finished, error=None,
                                durationMs=None)
                    thread["turns"].append(turn)
                # A retried delivery can succeed after Desktop cached the original failure.
                turn.update(status="completed", error=None)
                for item in turn["items"]:
                    if item["type"] == "userMessage":
                        # Preserve rich input metadata for a cached UI item.
                        if not item["content"] or "\n".join(p.get("text", "") for p in item["content"]) != question:
                            item["content"] = [{"type": "text", "text": question}]
                    elif item["type"] == "agentMessage":
                        item["text"] = answer
        if turns and self.coding_mail:
            from chat_coding import jobs_directory, refresh_coding_turn, turn_job
            if jobs_directory(thread_id).is_dir():
                for turn in thread["turns"]:
                    job = turn_job(self.coding_mail, thread_id, turn["id"])
                    if job:
                        refresh_coding_turn(turn, job)
                active = any(turn["status"] == "inProgress" for turn in thread["turns"])
                thread["status"] = {"type": "active", "activeFlags": []} if active else {"type": "idle"}
        return thread if turns else self.coding_status(thread)

    def coding_status(self, thread):
        if self.coding_mail:
            from chat_coding import jobs_directory, worker_running
            jobs = jobs_directory(thread["id"])
            if jobs.is_dir():
                active = any(worker_running(p.parent) for p in jobs.glob("*/request.json"))
                thread["status"] = {"type": "active", "activeFlags": []} if active else {"type": "idle"}
        return thread

    def list(self, params):
        with closing(sqlite3.connect(self.path)) as db:
            rows = [json.loads(row[0]) for row in db.execute("SELECT metadata FROM chats")]
        cwd = params.get("cwd")
        cwds = [cwd] if isinstance(cwd, str) else cwd
        def matches(row):
            return (not params.get("archived") and not params.get("parentThreadId")
                    and not params.get("attachedToThreadId") and not params.get("ancestorThreadId")
                    and not params.get("sectionId") and (cwds is None or row["cwd"] in cwds)
                    and (not params.get("projectId") or row["projectId"] == params["projectId"])
                    and (params.get("includedThreadIds") is None or row["id"] in params["includedThreadIds"])
                    and row["id"] not in (params.get("excludedThreadIds") or [])
                    and (not params.get("modelProviders") or row["modelProvider"] in params["modelProviders"])
                    and (not params.get("sourceKinds") or row["source"] in params["sourceKinds"])
                    and not params.get("originators")
                    and (params.get("searchTerm") or "").casefold() in (row["name"] + " " + row["preview"]).casefold())
        sort_key = "createdAt" if params.get("sortKey") == "created_at" else "updatedAt"
        rows = sorted(filter(matches, rows), key=lambda row: (row[sort_key], row["id"]),
                      reverse=params.get("sortDirection") != "asc")
        result = page(rows, params)
        for row in result["data"]:
            self.coding_status(row)
        return dict(result, readStates=None)

    def history_page(self, thread_id, params, *, items=False):
        turns = self.read(thread_id, turns=True)["turns"]
        if not items:
            if params.get("itemsView") == "notLoaded":
                turns = [dict(turn, items=[], itemsView="notLoaded") for turn in turns]
            return page(turns if params.get("sortDirection") == "asc" else turns[::-1], params)
        entries = [dict(turnId=turn["id"], item=item, startedAtMs=None, completedAtMs=None)
                   for turn in turns if params.get("turnId") in (None, turn["id"]) for item in turn["items"]]
        if "itemIds" in params:
            return {"data": [entry for entry in entries if entry["item"]["id"] in params["itemIds"]]}
        if params.get("sortDirection") == "desc":
            entries.reverse()
        return page(entries, params, key=lambda entry: entry["item"]["id"])
