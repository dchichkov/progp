"""Replay the Desktop read and resume requests after a fast Articoder reply."""
import json
import sqlite3
from pathlib import Path
import tempfile
import unittest

from codex_tui_fixture import serve_session
from desktop_history import DesktopHistory


class Session:
    def __init__(self, script):
        self.script = script
        self.outputs = []

    def __iter__(self):
        for msg in self.script(self):
            yield json.dumps(msg)

    def send(self, data):
        self.outputs.append(json.loads(data))

    def result(self, ident):
        return next(msg["result"] for msg in self.outputs if msg.get("id") == ident)


class DesktopHistoryTest(unittest.TestCase):
    def test_hydrate_completed_turn_over_fresh_connection(self):
        with tempfile.TemporaryDirectory() as tmp:
            root = Path(tmp).resolve()
            def first(session):
                yield {"id": 1, "method": "thread/start", "params": {"cwd": str(root)}}
                thread = session.result(1)["thread"]
                yield {"id": 2, "method": "turn/start", "params": {
                    "threadId": thread["id"], "input": [{"type": "text", "text": "test"}]}}
            writer = Session(first)
            serve_session(writer, root, False, root / "mail", desktop=True)
            finished = next(msg for msg in writer.outputs if msg.get("method") == "turn/completed")
            thread_id = finished["params"]["threadId"]
            turn = finished["params"]["turn"]
            self.assertEqual(turn["items"][-1]["phase"], "final_answer")
            self.assertEqual(turn["items"][0]["content"][0]["text_elements"], [])
            # Older clients and fixtures persisted text without the required span array.
            legacy = json.loads(json.dumps(turn))
            del legacy["items"][0]["content"][0]["text_elements"]
            with sqlite3.connect(DesktopHistory(root).path) as db:
                db.execute("UPDATE turns SET body=? WHERE id=?", (json.dumps(legacy), turn["id"]))
            def second(session):
                for i, method in enumerate(("thread/resume", "thread/turns/list", "thread/items/list")):
                    yield {"id": i, "method": method, "params": {"threadId": thread_id}}
                yield {"id": 3, "method": "thread/list", "params": {"cwd": str(root)}}
            reader = Session(second)
            serve_session(reader, root, False, root / "mail", desktop=True)
            self.assertEqual(reader.result(0)["thread"]["turns"], [turn])
            self.assertEqual(reader.result(1)["data"], [turn])
            self.assertEqual([e["item"] for e in reader.result(2)["data"]], turn["items"])
            self.assertEqual(reader.result(3)["data"][0]["id"], thread_id)

    def test_initial_resume_page_preserves_spans_and_rebuilds_plain_mail(self):
        with tempfile.TemporaryDirectory() as tmp:
            root = Path(tmp).resolve()
            mail = root / "mail"
            annotated = {"type": "text", "text": "(inspect thread)\n",
                         "text_elements": [{"byteRange": {"start": 1, "end": 8}, "placeholder": "inspect"}]}
            def first(session):
                yield {"id": 1, "method": "thread/start"}
                ident = session.result(1)["thread"]["id"]
                for i, part in enumerate((annotated, {"type": "text", "text": "(inspect coder)"}), 2):
                    yield {"id": i, "method": "turn/start", "params": {"threadId": ident, "input": [part]}}
            writer = Session(first)
            serve_session(writer, root, True, mail, desktop=True)
            ident = writer.result(1)["thread"]["id"]
            with sqlite3.connect(DesktopHistory(root).path) as db:
                db.execute("DELETE FROM turns WHERE id=?", (writer.result(3)["turn"]["id"],))

            def resume(session):
                yield {"id": 4, "method": "thread/resume", "params": {"threadId": ident, "excludeTurns": True,
                       "initialTurnsPage": {"itemsView": "full", "limit": 10}}}
            reader = Session(resume)
            serve_session(reader, root, True, mail, desktop=True)
            rebuilt, cached = reader.result(4)["initialTurnsPage"]["data"]
            self.assertEqual(rebuilt["items"][0]["content"],
                             [{"type": "text", "text": "(inspect coder)", "text_elements": []}])
            self.assertEqual(cached["items"][0]["content"], [annotated])
