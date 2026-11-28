import json
from pathlib import Path
import tempfile
import unittest
from unittest.mock import patch

from codex_tui_fixture import serve_session
from operator_bridge import granted_file, operator_turn
from operator_mail import open_operator, parse_request


REVIEW = '(review-request (revision "abcdef0") (expect (backend-calls (repair already-correct)) 0))'
ROOT = Path(__file__).resolve().parent


class OperatorBridgeTest(unittest.TestCase):
    def setUp(self):
        self.tmp = tempfile.TemporaryDirectory()
        self.addCleanup(self.tmp.cleanup)
        self.directory = Path(self.tmp.name).resolve()

    def request(self, form, turn):
        return operator_turn(form, self.directory, ROOT, turn)

    def test_correlated_review_and_grant(self):
        review = self.request(REVIEW, "review-turn")
        method, params = next(review)
        self.assertEqual(method, "item/tool/requestUserInput")
        self.assertIn("abcdef0", params["questions"][0]["question"])
        with self.assertRaises(StopIteration) as done:
            review.send({"answers": {"coverage": {"answers": ["Missing test"]}}})
        self.assertIn("(review missing-test)", done.exception.value)
        target = self.directory / "review-2.sexp"
        export = self.request("(save-review! 2)", "grant-turn")
        method, params = next(export)
        self.assertEqual(method, "item/permissions/requestApproval")
        entry = params["permissions"]["fileSystem"]["entries"][0]
        self.assertEqual(entry["path"]["path"], str(target))
        with patch("operator_bridge.sandbox_worker") as worker, self.assertRaises(StopIteration):
            export.send({"permissions": params["permissions"], "scope": "session"})
        self.assertEqual(worker.call_args.kwargs["writable"], target)
        self.assertIn("(review missing-test)", worker.call_args.kwargs["input_text"])
        denied = self.request("(save-review! 2)", "deny-turn")
        next(denied)
        with patch("operator_bridge.sandbox_worker") as worker, self.assertRaises(StopIteration):
            denied.send({"permissions": {"fileSystem": {"write": [str(target.parent)]}}})
        worker.assert_not_called()
        with self.assertRaises(ValueError):
            granted_file({"permissions": params["permissions"], "strictAutoReview": True}, target)
        self.assertFalse(granted_file({"permissions": {"fileSystem": {"write": str(target) + ".other"}}}, target))
        self.assertFalse(target.exists())

    def test_form_language_is_closed(self):
        for source in ["(sandbox inspect) (sandbox inspect)", "(sandbox (run sh))",
                       "(sandbox (test clamp (eval value)))", "(save-review! 0)",
                       "(save-review! 999999999999999999999)", '"(sandbox inspect)"']:
            with self.subTest(source=source), self.assertRaises(ValueError):
                parse_request(source)

    def test_interruption_ignores_stale_answer(self):
        sent = []
        def frames():
            yield {"id": 1, "method": "thread/start"}
            thread = sent[0]["result"]["thread"]["id"]
            yield {"id": 2, "method": "turn/start", "params": {
                "threadId": thread, "input": [{"type": "text", "text": REVIEW}]}}
            prompt = sent[-1]
            context = {k: prompt["params"][k] for k in ("turnId", "threadId")}
            yield {"id": "wrong", "result": {}}
            yield {"id": 3, "method": "thread/read"}
            yield {"id": 4, "method": "turn/interrupt", "params": context}
            yield {"id": prompt["id"], "result": {"answers": {"coverage": {"answers": ["Covered"]}}}}

        class Socket:
            def send(self, message):
                sent.append(json.loads(message))

            def __iter__(self):
                return map(json.dumps, frames())

        serve_session(Socket(), self.directory, False, self.directory)
        completed = [m for m in sent if m.get("method") == "turn/completed"]
        self.assertEqual([m["params"]["turn"]["status"] for m in completed], ["interrupted"])
        db = open_operator(self.directory)
        self.addCleanup(db.close)
        self.assertEqual(db.execute("SELECT body,parent FROM messages ORDER BY id").fetchall(),
                         [(REVIEW, None), ("(cancelled)", 1)])


if __name__ == "__main__":
    unittest.main()
