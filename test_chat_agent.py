import json
import sqlite3
import subprocess
from pathlib import Path
import tempfile
import unittest
from unittest.mock import Mock, patch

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
            reply = source_of(pattern).replace("(text answer)", '"It was cedar."')
            return {"source": f"(reply-with {reply})"}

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

    def test_coding_action_from_model_delivers_one_correlated_receipt(self):
        def invoke(policy, prompt):
            self.assertIn("(code-status)", prompt)
            return {"source": '(code "Fix chat history")'}

        with tempfile.TemporaryDirectory() as tmp, patch("chat_coding.start_coding", return_value="started") as start:
            args = Path(tmp), "own-thread", "one", "Delegate the chat history fix to the project coder", []
            self.assertEqual(respond(invoke, *args), "started")
            self.assertEqual(respond(None, *args), "started")
            start.assert_called_once_with("own-thread", "1", "Fix chat history", "subscription", event="one")
            with patch("chat_coding.coding_status", return_value="passed") as status:
                self.assertEqual(respond(None, Path(tmp), "own-thread", "two", "(code-status)", []), "passed")
                status.assert_called_once_with("own-thread")

    def test_confirmation_after_finished_job_uses_latest_proposal(self):
        import chat_coding
        tid = "nickname-chat"
        actor = "coder-3cddb0140c14b5f1d07ddb305c4eb4a8@progp.test"
        proposal = "Delegate a change to give coders short display names"
        with tempfile.TemporaryDirectory() as tmp, patch("chat_coding.ROOT", Path(tmp)):
            mail = Path(tmp) / "mail"
            with patch("chat_coding.start_coding", return_value="Project coder is running."):
                respond(None, mail, tid, "reader", '(code "Raise the reader limit")', [])
            job = chat_coding.job_directory(tid, 1)
            (job / "run").mkdir(parents=True)
            (job / "request.json").write_text(json.dumps(dict(base="abc", goal="Raise the reader limit", identity=actor)))
            (job / "run/report.json").write_text(json.dumps(dict(status="passed", branch="reader-limit", commit="def")))
            def advise(policy, prompt):
                self.assertIn("Project coder passed", prompt)
                self.assertNotIn("Project coder is running.", prompt)
                pattern, = turn_field(hy.read(prompt), hy.models.Symbol("reply-with"))
                return {"source": source_of(pattern).replace("(text answer)", json.dumps(proposal))}
            self.assertEqual(respond(advise, mail, tid, "suggest", "Could we shorten coder names?", []), proposal)

            prompts = []
            def accept(policy, prompt):
                prompts.append(prompt)
                if len(prompts) == 1:
                    return {"source": "(code-status)"}
                return {"source": f'(code "{proposal}")'}
            with patch("chat_coding.start_coding", return_value="Nickname job started") as launch:
                args = mail, tid, "accept", "sounds good", []
                self.assertEqual(respond(accept, *args), "Nickname job started")
                self.assertEqual(respond(None, *args), "Nickname job started")
                launch.assert_called_once_with(tid, "5", proposal, "subscription", event="accept")
            self.assertEqual(len(prompts), 2)
            self.assertIn('(assistant "' + proposal + '")', prompts[0])
            self.assertIn("(coding-run ", prompts[1])
            self.assertIn("Project coder passed", prompts[1])
            self.assertNotIn("change.patch", prompts[1])
            self.assertNotIn(actor, prompts[1])
            status = respond(None, mail, tid, "status", "(code-status)", [])
            self.assertIn("change.patch", status)
            name = chat_coding.coder_name(actor)
            self.assertIn(name, status)
            self.assertNotIn(actor, status)
            lookup = respond(None, mail, tid, "identity", "(inspect coder-address)", [])
            self.assertIn(name, lookup)
            self.assertIn(actor, lookup)

    def test_colliding_coder_names_keep_their_assigned_suffix(self):
        import chat_coding
        with tempfile.TemporaryDirectory() as tmp, patch("chat_coding.ROOT", Path(tmp)):
            first = "coder-" + "0" * 32 + "@progp.test"
            period = len(chat_coding._COLORS) * len(chat_coding._ANIMALS)
            second = f"coder-{period:032x}@progp.test"
            name = chat_coding.coder_name(first)
            self.assertEqual(chat_coding.coder_name(second), name + "-2")
            self.assertEqual(chat_coding.coder_name(second), name + "-2")
            self.assertEqual(chat_coding.coder_name(first), name)
            self.assertEqual(chat_coding.coder_name("editor@progp.test"), "editor@progp.test")

    def test_model_can_submit_the_advertised_plan_and_replay_its_receipt(self):
        from plan_submission import example, interface
        plan = source_of(example)
        def invoke(policy, prompt):
            self.assertIn(source_of(interface), prompt)
            return {"source": plan}
        with tempfile.TemporaryDirectory() as tmp, patch("chat_coding.start_coding", return_value="queued") as start:
            args = Path(tmp), "plans", "one", "Delegate a repair to a fork", []
            self.assertEqual(respond(invoke, *args), "queued")
            self.assertEqual(respond(None, *args), "queued")
            start.assert_called_once_with("plans", "1", "Execute the submitted Articoder plan.",
                                          "subscription", event="one", plan=plan)
            def denied(policy, prompt):
                self.assertNotIn("(project-plans ", prompt)
                return {"source": plan}
            with self.assertRaisesRegex(ValueError, "read-only"):
                respond(denied, Path(tmp), "reader", "one", "Delegate a change", [], writable=False)
            self.assertEqual(start.call_count, 1)

    def test_bad_plan_never_launches_a_job(self):
        from plan_submission import example
        plan = source_of(example)
        invalid = [plan + " " + plan, plan.replace("(fork repo)", "(import os)"),
                   plan.replace(" coder (goal", " (eval repo) (goal"),
                   plan.replace("test_feature", "../test_feature"), plan.replace(" coder (goal", " (goal")]
        with tempfile.TemporaryDirectory() as tmp, patch("chat_coding.start_coding") as start:
            for n, source in enumerate(invalid):
                with self.subTest(source=source), self.assertRaises(ValueError):
                    respond(None, Path(tmp), "plans", str(n), source, [])
            start.assert_not_called()

    def test_coding_action_requires_one_literal_goal(self):
        with tempfile.TemporaryDirectory() as tmp, patch("chat_coding.start_coding") as start:
            for index, expr in enumerate(['(code (files))', '(code "")', '(code "change") (code-status)']):
                with self.subTest(expr=expr), self.assertRaises(ValueError):
                    respond(None, Path(tmp), "thread", str(index), expr, [])
            start.assert_not_called()

    def test_old_kickoff_replays_finished_job_on_its_originating_turn(self):
        import chat_coding
        with tempfile.TemporaryDirectory() as tmp, patch("chat_coding.ROOT", Path(tmp)):
            home = Path(tmp)
            history = DesktopHistory(home, home / "mail")
            thread = {"id": "original", "turns": [], "status": {"type": "idle"}}
            history.save(thread)
            with patch("chat_coding.start_coding", return_value="Project coder is running."):
                respond(None, home / "mail", "original", "launch", '(code "Add search")', [])
            job = chat_coding.job_directory("original", 1)
            run = job / "run"
            run.mkdir(parents=True)
            (job / "request.json").write_text(json.dumps({"base": "abc", "goal": "Add search"}))
            (job / "worker.lock").touch()
            (run / "report.json").write_text(json.dumps({"status": "failed", "error": "No passing edit",
                                                        "attempts": [{"rejected": "Invalid edit path"}]}))
            with sqlite3.connect(run / "activity.sqlite3") as db:
                db.execute("CREATE TABLE calls(stage TEXT, started_at TEXT)")
                db.execute("INSERT INTO calls VALUES ('edit','2026-11-28T05:43:00+00:00')")
            restored, = history.read("original", turns=True)["turns"]
            self.assertEqual(restored["id"], "launch")
            self.assertEqual(restored["status"], "completed")
            result = restored["items"][-1]["text"]
            self.assertIn("Preparing an edit", result)
            self.assertIn("No passing edit", result)
            self.assertIn("Invalid edit path", result)
            self.assertEqual(history.history_page("original", {})["data"], [restored])

    def test_status_live_and_resumed_share_the_worker_report(self):
        import fcntl
        import chat_coding
        with tempfile.TemporaryDirectory() as tmp, patch("chat_coding.ROOT", Path(tmp)):
            home = Path(tmp)
            mail = home / "mail"
            history = DesktopHistory(home, coding_mail=mail)
            thread = {"id": "chat", "name": "repair", "preview": "", "updatedAt": 1, "turns": [], "status": {"type": "idle"}}
            turn = {"id": "launch", "status": "completed", "startedAt": 1, "items": [{"text": "Started"}]}
            history.save(thread, turn)
            job = chat_coding.job_directory("chat", 1)
            run = job / "run"
            run.mkdir(parents=True)
            (job / "request.json").write_text(json.dumps({"base": "abc", "goal": "Repair", "event": "launch"}))
            report = run / "report.json"
            report.write_text('{"status":"running"}')
            with (job / "worker.lock").open("wb") as lock:
                fcntl.flock(lock, fcntl.LOCK_EX)
                self.assertIn("Running.", chat_coding.coding_status("chat"))
                self.assertFalse(chat_coding.refresh_coding_turn(turn, job))
                restored = history.read("chat", turns=True)
                self.assertEqual(restored["turns"], [turn])
                self.assertEqual(history.list({})["data"][0]["status"]["type"], "active")
                # The report can be final while the worker is still exiting.
                report.write_text(json.dumps({"status": "passed", "branch": "repair", "commit": "abc"}))
                self.assertTrue(chat_coding.refresh_coding_turn(turn, job))
                self.assertEqual(turn["items"][-1]["text"], chat_coding.coding_status("chat"))
                self.assertEqual(history.read("chat", turns=True)["turns"], [turn])
                self.assertEqual(history.read("chat")["status"]["type"], "idle")
            # An abandoned run gets one durable terminal result, including its completion time.
            report.write_text('{"status":"running"}')
            self.assertIn("Worker exited", chat_coding.coding_status("chat"))
            self.assertEqual(json.loads(report.read_text())["status"], "failed")
            self.assertTrue(chat_coding.refresh_coding_turn(turn, job))
            self.assertEqual(history.read("chat", turns=True)["turns"], [turn])
            report.write_text('{"status":')
            self.assertEqual(chat_coding.run_report(job)["status"], "failed")
            self.assertEqual(report.with_suffix(".incomplete").read_text(), '{"status":')

    def test_message_id_used_as_git_revision_is_repairable_in_the_same_turn(self):
        import chat_coding
        from repo_views import UnknownGitRevision
        turn_id = "2c341441-7f82-48fc-b3c7-4f6bfbdfb0bd"
        invalid = f'(code "Fix the board" "{turn_id}")'
        prompts = []
        def propose(policy, prompt):
            prompts.append(prompt)
            return {"source": invalid if len(prompts) == 1 else '(code "Fix the board")'}

        with tempfile.TemporaryDirectory() as tmp, patch("chat_coding.ROOT", Path(tmp)):
            subprocess.run(["git", "init", "-q", tmp], check=True)
            mail = Path(tmp) / "mail"
            # Exercise the real revision resolver, stopping at the worker boundary on success.
            original = chat_coding.start_coding
            launch = Mock(return_value="Started: Fix the board")
            def start(thread, parent, goal, backend, ref=None, *, event=None):
                if ref is not None:
                    return original(thread, parent, goal, backend, ref)
                return launch(thread, parent, goal, backend)
            with patch("chat_coding.start_coding", side_effect=start):
                result = respond(propose, mail, "test", turn_id, "Please delegate the board fix", [])
                self.assertIn("Fix the board", result)
                self.assertIn("Unknown Git revision", prompts[1])
                self.assertIn(turn_id, prompts[1].split("Unknown Git revision", 1)[1])
                self.assertEqual(len(prompts), 2)
                launch.assert_called_once_with("test", "1", "Fix the board", "subscription")
                self.assertEqual(respond(None, mail, "test", turn_id, "Please delegate the board fix", []), result)
                with self.assertRaisesRegex(UnknownGitRevision, "Unknown Git revision"):
                    respond(None, mail, "test", "explicit", invalid, [])
                launch.assert_called_once()

    def test_model_reply_requires_text_form(self):
        with tempfile.TemporaryDirectory() as tmp, self.assertRaises(ValueError):
            respond(lambda *_: {"source": "(other 123)"}, Path(tmp), "test", "turn", "hello", [])

    def test_echoed_label_cannot_change_mail_routing_or_add_forms(self):
        from turn_forms import validated_reply
        from chat_agent import chat
        pattern = chat(1, "one-reply").pattern
        answer = source_of(pattern).replace("(text answer)", '"Received"')
        for form in [answer.replace("operator@", "other@"), answer.replace("one-reply", "other"),
                     answer.replace("in-reply-to 1", "in-reply-to 2"), answer + " (extra)",
                     f"(reply-with {answer})"]:
            with self.subTest(form=form), self.assertRaises(ValueError):
                validated_reply(pattern, hy.read(f"(reply-with {form})"))

    def test_replaying_a_delivered_request_uses_its_receipt(self):
        with tempfile.TemporaryDirectory() as tmp:
            def invoke(policy, prompt):
                return {"source": '(answer "Hi" (send! "operator@progp.test" '
                                  "\'(chat-reply (ref \"one-reply\")) :in-reply-to 1))"}
            args = Path(tmp), "test", "one", "hello", []
            self.assertEqual(respond(invoke, *args), "Hi")
            self.assertEqual(respond(lambda *_: self.fail("Repeated inference"), *args), "Hi")


class ChatAccessTest(unittest.TestCase):
    def test_default_write_and_explicit_read_only_survive_resume(self):
        with tempfile.TemporaryDirectory() as tmp, patch("chat_coding.start_coding", return_value="started") as start:
            root = Path(tmp)
            def first(session):
                yield {"id": 1, "method": "thread/start"}
                tid = session.result(1)["thread"]["id"]
                self.assertEqual(session.result(1)["sandbox"]["type"], "workspaceWrite")
                yield {"id": 2, "method": "turn/start", "params": {"threadId": tid,
                       "input": [{"type": "text", "text": '(code "edit")'}]}}
                yield {"id": 3, "method": "turn/start", "params": {"threadId": tid, "permissions": ":read-only",
                       "input": [{"type": "text", "text": '(code "blocked")'}]}}
            session = Session(first)
            serve_session(session, root, True, root / "mail", desktop=True)
            tid = session.result(1)["thread"]["id"]
            turns = [m["params"]["turn"] for m in session.outputs if m.get("method") == "turn/completed"]
            self.assertEqual([t["status"] for t in turns], ["completed", "failed"])
            self.assertIn("read-only", turns[-1]["error"]["message"])
            def followup(_):
                yield {"id": 1, "method": "thread/resume", "params": {"threadId": tid}}
                yield {"id": 2, "method": "turn/start", "params": {"threadId": tid,
                       "input": [{"type": "text", "text": '(inspect harness)'}]}}
            resumed = Session(followup)
            serve_session(resumed, root, True, root / "mail", desktop=True)
            self.assertEqual(resumed.result(1)["sandbox"]["type"], "readOnly")
            turn = next(m["params"]["turn"] for m in resumed.outputs if m.get("method") == "turn/completed")
            self.assertIn('(coding-actions "(code-status)")', turn["items"][-1]["text"])
            start.assert_called_once()
