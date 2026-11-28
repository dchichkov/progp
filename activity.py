"""Local operator journal for model traffic. Each invocation gets its own connection."""
import argparse
from contextlib import closing
from contextvars import ContextVar
from datetime import datetime, timezone
import json
import os
from pathlib import Path
import sqlite3
import tempfile
import time
from uuid import uuid4


_active_call = ContextVar("articoder_activity_call", default=None)
POLICY_FIELDS = ("model", "tier", "effort", "cache_key", "document_context")
REPLY_FIELDS = ("source", "error", "model", "service_tier", "id", "usage", "subscription", "fixture")


def now():
    return datetime.now(timezone.utc).isoformat(timespec="microseconds")


def transport_event(kind, **fields):
    """Adapters supply public protocol fields only, never credentials or hidden reasoning."""
    active = _active_call.get()
    if active is not None:
        db, call_id = active
        db.execute("INSERT INTO events(call_id,at,kind,data) VALUES(?,?,?,?)",
                   (call_id, now(), kind, json.dumps(fields, ensure_ascii=False)))


class Journal:
    def __init__(self, invoke, path, backend):
        self.invoke = invoke
        self.path = Path(path).resolve()
        self.backend = backend
        # Create the file privately even when the run directory already exists.
        fd = os.open(self.path, os.O_CREAT | os.O_WRONLY, 0o600)
        os.close(fd)
        with closing(self.connect()) as db:
            db.executescript("""
                CREATE TABLE IF NOT EXISTS calls (
                    id TEXT PRIMARY KEY, started_at TEXT NOT NULL, finished_at TEXT, seconds REAL,
                    backend TEXT NOT NULL, actor TEXT, stage TEXT, policy TEXT NOT NULL, input TEXT NOT NULL,
                    status TEXT NOT NULL, response TEXT, error TEXT, decision TEXT, detail TEXT);
                CREATE TABLE IF NOT EXISTS events (
                    seq INTEGER PRIMARY KEY, call_id TEXT NOT NULL REFERENCES calls(id),
                    at TEXT NOT NULL, kind TEXT NOT NULL, data TEXT NOT NULL);
                CREATE INDEX IF NOT EXISTS events_by_call ON events(call_id,seq);
            """)

    def connect(self):
        return sqlite3.connect(self.path, timeout=15, isolation_level=None)

    def __call__(self, policy, prompt, *, actor=None, stage=None):
        call_id = uuid4().hex
        start = time.monotonic()
        settings = {key: policy[key] for key in POLICY_FIELDS if key in policy}
        with closing(self.connect()) as db:
            db.execute("""INSERT INTO calls(id,started_at,backend,actor,stage,policy,input,status)
                          VALUES(?,?,?,?,?,?,?,'started')""",
                       (call_id, now(), self.backend, actor, stage, json.dumps(settings), prompt))
            token = _active_call.set((db, call_id))
            try:
                reply = self.invoke(policy, prompt)
                response = {key: reply[key] for key in REPLY_FIELDS if key in reply}
                error = reply.get("error")
                status = "failed" if "error" in reply else "returned"
                db.execute("""UPDATE calls SET finished_at=?,seconds=?,status=?,response=?,error=? WHERE id=?""",
                           (now(), time.monotonic() - start, status, json.dumps(response, ensure_ascii=False), error, call_id))
                return {**reply, "activity_id": call_id}
            except BaseException as exc:
                status = "failed" if isinstance(exc, Exception) else "interrupted"
                db.execute("UPDATE calls SET finished_at=?,seconds=?,status=?,error=? WHERE id=?",
                           (now(), time.monotonic() - start, status, f"{type(exc).__name__}: {exc}", call_id))
                exc.activity_id = call_id
                raise
            finally:
                _active_call.reset(token)


def model_call(invoke, policy, prompt, actor, stage):
    if isinstance(invoke, Journal):
        return invoke(policy, prompt, actor=actor, stage=stage)
    return invoke(policy, prompt)


def disposition(invoke, reply, decision, detail=None):
    if isinstance(invoke, Journal) and "activity_id" in reply:
        with closing(invoke.connect()) as db:
            db.execute("UPDATE calls SET decision=?,detail=? WHERE id=?",
                       (decision, detail, reply["activity_id"]))


def demo_journal(invoke, backend, name):
    root = Path(".articoder-runs")
    root.mkdir(exist_ok=True)
    directory = Path(tempfile.mkdtemp(prefix=name + "-", dir=root))
    journal = Journal(invoke, directory / "activity.sqlite3", backend)
    print(f"Model activity: {journal.path}", flush=True)
    return journal


def main():
    cli = argparse.ArgumentParser(description="Inspect recorded Articoder model traffic.")
    cli.add_argument("database", type=Path)
    cli.add_argument("--id", help="show the complete input, response and protocol events for this call")
    args = cli.parse_args()
    with closing(sqlite3.connect(args.database.resolve().as_uri() + "?mode=ro", uri=True)) as db:
        db.row_factory = sqlite3.Row
        if args.id:
            row = db.execute("SELECT * FROM calls WHERE id=?", (args.id,)).fetchone()
            if row is None:
                cli.exit(1, "Unknown call ID.\n")
            item = dict(row)
            item["policy"] = json.loads(item["policy"])
            if item["response"] is not None:
                item["response"] = json.loads(item["response"])
            item["events"] = [dict(at=e["at"], kind=e["kind"], data=json.loads(e["data"]))
                              for e in db.execute("SELECT * FROM events WHERE call_id=? ORDER BY seq", (args.id,))]
            print(json.dumps(item, ensure_ascii=False, indent=2))
        else:
            print("CALL ID  UTC START  BACKEND  ACTOR  STAGE  STATUS  DECISION  INPUT TOKENS  OUTPUT TOKENS  CACHED INPUT")
            for row in db.execute("""SELECT id,started_at,backend,actor,stage,status,decision,
                        json_extract(response,'$.usage.input_tokens'),
                        json_extract(response,'$.usage.output_tokens'),
                        coalesce(json_extract(response,'$.usage.cached_input_tokens'),
                                 json_extract(response,'$.usage.input_tokens_details.cached_tokens'))
                        FROM calls ORDER BY rowid"""):
                print("  ".join(str(value) if value is not None else "-" for value in row))


if __name__ == "__main__":
    main()
