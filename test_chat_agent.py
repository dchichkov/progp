import sqlite3
from pathlib import Path
import tempfile
import unittest
from unittest.mock import patch

import hy
from agent_forms import source_of
from chat_agent import respond
from desktop_history import DesktopHistory
from turn_forms import turn_field
from codex_tui_fixture import serve_session
from test_desktop_history import Session


class ChatTurnTest(unittest.TestCase):
    def test_desktop_delivers_text_and_replays_only_this_chat(self):
        prompts = []
        def invoke(policy, prompt):
            prompts.append(prompt)
            pattern, = turn_field(hy.read(prompt), hy.models.Symbol("reply-with"))
            return {"source": source_of(pattern).replace("(text answer)", '"It was cedar."')}

        with tempfile.TemporaryDirectory() as tmp, patch(
                "codex_tui_fixture.subscription_client", return_value=invoke):
            root = Path(tmp).resolve()
            def first(session):
                yield {"id": 1, "method": "thread/start"}
                yield {"id": 2, "method": "turn/start", "params": {
                    "threadId": session.result(1)["thread"]["id"],
                    "input": [{"type": "text", "text": "(remember cedar)"}]}}
            initial = Session(first)
            serve_session(initial, root, True, root / "mail", desktop=True)
            tid = initial.result(1)["thread"]["id"]
            def second(session):
                yield {"id": 3, "method": "thread/resume", "params": {"threadId": tid, "excludeTurns": True}}
                yield {"id": 4, "method": "turn/start", "params": {
                    "threadId": tid, "input": [{"type": "text", "text": "Which tree?"}]}}
            followup = Session(second)
            serve_session(followup, root, True, root / "mail", desktop=True)
            # Lose the Desktop projection of the latest turn, as after a disconnect.
            history = DesktopHistory(root, root / "mail" / "chats")
            with sqlite3.connect(history.path) as cache:
                cache.execute("DELETE FROM turns WHERE rowid=(SELECT max(rowid) FROM turns)")
            restored = history.read(tid, turns=True)["turns"]
            self.assertEqual(len(restored), 2)
            self.assertEqual(restored[1]["items"][0]["content"][0]["text"], "Which tree?")
            self.assertEqual(restored[1]["items"][1]["text"], "It was cedar.")
            separate = Session(first)
            serve_session(separate, root, True, root / "mail", desktop=True)
            db = sqlite3.connect(root / "mail" / "chats" / (tid + ".sqlite3"))
            try:
                rows = db.execute("SELECT id,sender,body,parent FROM messages ORDER BY id").fetchall()
                self.assertEqual(len(rows), 4)
                self.assertEqual(rows[1][3], rows[0][0])
                self.assertEqual(rows[2][3], rows[1][0])
                self.assertEqual(rows[3][3], rows[2][0])
                self.assertTrue(all("cedar" not in row[2] for row in rows))
                self.assertEqual(db.execute("SELECT count(*) FROM turns WHERE receipt IS NOT NULL").fetchone()[0], 2)
            finally:
                db.close()
        self.assertEqual(len(prompts), 3)
        self.assertIn('(user "(remember cedar)")', prompts[1])
        self.assertIn('(assistant "It was cedar.")', prompts[1])
        self.assertIn('(message "Which tree?")', prompts[1])
        self.assertNotIn('(exchange ', prompts[2])
        turn = next(m["params"]["turn"] for m in followup.outputs if m.get("method") == "turn/completed")
        self.assertEqual(turn["items"][-1]["text"], "It was cedar.")

    def test_model_reply_requires_text_form(self):
        with tempfile.TemporaryDirectory() as tmp, self.assertRaises(ValueError):
            respond(lambda *_: {"source": "(other 123)"}, Path(tmp), "test", "turn", "hello", [])

    def test_replaying_a_delivered_request_uses_its_receipt(self):
        with tempfile.TemporaryDirectory() as tmp:
            def invoke(policy, prompt):
                return {"source": '(answer "Hi" (send! "operator@progp.test" '
                                  "\'(chat-reply (ref \"one-reply\")) :in-reply-to 1))"}
            args = Path(tmp), "test", "one", "hello", []
            self.assertEqual(respond(invoke, *args), "Hi")
            self.assertEqual(respond(lambda *_: self.fail("Repeated inference"), *args), "Hi")
