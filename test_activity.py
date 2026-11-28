import io
import json
from contextlib import closing
from pathlib import Path
import sqlite3
from subprocess import CompletedProcess
from tempfile import TemporaryDirectory
import unittest
from unittest.mock import patch

from activity import Journal, model_call
from runtime import sol_client
from subscription import subscription_client


class ModelActivity(unittest.TestCase):
    def setUp(self):
        directory = TemporaryDirectory()
        self.addCleanup(directory.cleanup)
        self.path = Path(directory.name) / "activity.sqlite3"

    def rows(self, query):
        with closing(sqlite3.connect(self.path)) as db:
            return db.execute(query).fetchall()

    def test_attempt_is_durable_before_inference_and_errors_survive(self):
        def failing(policy, prompt):
            self.assertEqual(self.rows("SELECT input,status FROM calls"), [(prompt, "started")])
            raise RuntimeError("provider disconnected")

        with self.assertRaises(RuntimeError) as error:
            model_call(Journal(failing, self.path, "subscription"), {"model": "test"},
                       "(turn reply)", "reviewer@test", "reply")
        self.assertEqual(self.rows("SELECT id,status,actor,stage,error FROM calls"),
                         [(error.exception.activity_id, "failed", "reviewer@test", "reply", "RuntimeError: provider disconnected")])
        retry = Journal(lambda p, s: {"error": "rate limit"}, self.path, "subscription")
        reply = model_call(retry, {}, "(turn reply)", "reviewer@test", "reply")
        self.assertNotEqual(reply["activity_id"], error.exception.activity_id)
        self.assertEqual(self.rows("SELECT status,error FROM calls ORDER BY rowid")[-1], ("failed", "rate limit"))
        self.assertEqual(self.path.stat().st_mode & 0o777, 0o600)

    def test_subscription_keeps_visible_text_on_protocol_failure(self):
        usage = {"input_tokens": 80, "cached_input_tokens": 40, "output_tokens": 10}
        events = [
            {"type": "item.completed", "item": {"type": "reasoning", "text": "private-internals"}},
            {"type": "item.completed", "item": {"type": "agent_message", "text": " (first) \n"}},
            {"type": "item.completed", "item": {"type": "agent_message", "text": "(second)"}},
            {"type": "turn.completed", "usage": usage},
        ]
        with patch("subscription.subprocess.run", side_effect=[
            CompletedProcess([], 0, "Logged in using ChatGPT", ""),
            CompletedProcess([], 0, '\n'.join(map(json.dumps, events)), ""),
        ]):
            client = Journal(subscription_client(), self.path, "subscription")
            reply = model_call(client, {"model": "test", "effort": "low"}, "prompt", "coder", "repair")
        self.assertIn("error", reply)
        stored = json.loads(self.rows("SELECT response FROM calls")[0][0])
        self.assertEqual(stored["usage"]["input_tokens_details"]["cached_tokens"], 40)
        self.assertEqual(stored["usage"]["output_tokens"], 10)
        data = [json.loads(row[0])["item"] for row in self.rows("SELECT data FROM events WHERE kind='codex.item.completed' ORDER BY seq")]
        self.assertEqual(data, [{"type": "reasoning"}, {"type": "agent_message", "text": " (first) \n"},
                                {"type": "agent_message", "text": "(second)"}])

    def test_api_options_usage_and_visible_output_exclude_auth(self):
        response = {"status": "completed", "id": "response-id", "model": "test", "usage": {"output_tokens": 2},
                    "output": [{"type": "reasoning", "summary": "private-internals"},
                               {"type": "message", "content": [{"type": "output_text", "text": " (ok) \n"}]}]}
        policy = {"model": "test", "tier": "default", "effort": "low", "cache_key": "test",
                  "unrelated": "private-internals"}
        with patch("runtime.urlopen", return_value=io.BytesIO(json.dumps(response).encode())) as http:
            reply = model_call(Journal(sol_client("private-credential"), self.path, "api"), policy,
                               "(turn test)", "coder", "repair")
        self.assertEqual(http.call_args.args[0].get_header("Authorization"), "Bearer private-credential")
        self.assertEqual(reply["source"], "(ok)")
        settings, result = self.rows("SELECT policy,response FROM calls")[0]
        self.assertEqual(json.loads(result)["usage"], {"output_tokens": 2})
        data = [row[0] for row in self.rows("SELECT data FROM events ORDER BY seq")]
        self.assertEqual(json.loads(data[0])["max_output_tokens"], 1024)
        self.assertEqual(json.loads(data[-1])["text"], " (ok) \n")
        captured = settings + result + "".join(data)
        self.assertNotIn("private-credential", captured)
        self.assertNotIn("private-internals", captured)
