import json
import sqlite3
import subprocess
from unittest.mock import patch
import tempfile
import unittest
from pathlib import Path

import hy
from agent_forms import source_of
from chat_agent import respond
from turn_forms import turn_field


class ChatInspectionTest(unittest.TestCase):
    def setUp(self):
        tmp = tempfile.TemporaryDirectory()
        self.addCleanup(tmp.cleanup)
        self.directory = Path(tmp.name)

    def direct(self, text, key="turn"):
        return respond(None, self.directory, "test", key, text, [], "fixture")

    def test_direct_forms_execute_and_replay_through_mail(self):
        text = "(eval (+ 30 (run-clamp (min upper (max lower value)) 9 0 5)))"
        self.assertEqual(self.direct(text), "```lisp\n35\n```")
        self.assertEqual(self.direct(text), "```lisp\n35\n```")
        self.assertIn("(defagent coder", self.direct("(inspect coder)", "coder"))
        self.assertIn('(id "test") (message 5) (messages 5)', self.direct("(inspect thread)", "thread"))
        self.assertIn('(source "coder.arti"', self.direct('(eval (source "coder.arti" 1 3))', "source"))
        for i, bad in enumerate(['(eval (source ".git/config" 1 1))', '(eval (import os))',
                                 '(eval 0) (eval 1)', '(eval #macro)', '(eval (max 1 (list 2)))']):
            with self.subTest(bad=bad), self.assertRaises(ValueError):
                self.direct(bad, f"bad-{i}")

    def test_chat_can_inspect_its_active_worker(self):
        job = self.directory / "job"
        (job / "run").mkdir(parents=True)
        (job / "request.json").write_text(json.dumps({"goal": "Ship"}))
        child = {"identity": "worker@progp.test", "goal": "Verify readiness", "step": "edit",
                 "status": "running", "report": "/private/child", "evidence": "private decision"}
        (job / "run" / "report.json").write_text(json.dumps({"children": [child]}))
        with patch("chat_inspection.latest_job", return_value=job) as latest:
            result = self.direct("(eval (progress))")
            latest.assert_called_once_with("test")
        self.assertIn('(child (actor "worker@progp.test") (goal "Verify readiness")', result)
        self.assertIn('(status "running") (step "edit")', result)
        self.assertNotIn("private", result)

    def test_model_receives_executed_observation_then_sends_reply(self):
        prompts = []
        def invoke(policy, prompt):
            prompts.append(prompt)
            if len(prompts) == 1:
                return {"source": "(eval (+ 123 321))"}
            self.assertIn('(observation "(eval (+ 123 321))" "444")', prompt)
            pattern, = turn_field(hy.read(prompt), hy.models.Symbol("reply-with"))
            return {"source": source_of(pattern).replace("(text answer)", '"The result was 444."')}
        self.assertEqual(respond(invoke, self.directory, "test", "key", "Please calculate.", []),
                         "The result was 444.")
        self.assertEqual(len(prompts), 2)
        with sqlite3.connect(self.directory / "test.sqlite3") as db:
            self.assertEqual(db.execute("SELECT expression,result FROM observations").fetchone(),
                             ("(eval (+ 123 321))", "444"))

    def test_last_call_can_only_answer_and_replays_its_receipt(self):
        for key, compliant in (("answered", True), ("ignored", False)):
            prompts = []
            def model(_, prompt):
                prompts.append(prompt)
                if len(prompts) <= 3:
                    return {"source": "(eval (+ 20 22))"}
                self.assertIn("Return the addressed answer now", prompt)
                self.assertNotIn("(capabilities ", prompt)
                self.assertNotIn("(effect ", prompt)
                if compliant:
                    reply, = turn_field(hy.read(prompt), hy.models.Symbol("reply-with"))
                    return {"source": source_of(reply).replace("(text answer)", '"Verified 42."')}
                return {"source": '(code "Run a job")'}
            with patch("chat_coding.start_coding") as launch:
                args = self.directory, key, key, "Verify the calculation", [], "fixture"
                response = respond(model, *args)
                self.assertEqual(respond(None, *args), response)
                self.assertEqual(len(prompts), 4)
                self.assertIn("42", response)
                self.assertEqual("action limit" in response, not compliant)
                launch.assert_not_called()

    def test_model_receives_inspection_error(self):
        def invoke(policy, prompt):
            if '(observations ' not in prompt:
                return {"source": "(eval (import os))"}
            self.assertIn("Unknown inspection form", prompt)
            pattern, = turn_field(hy.read(prompt), hy.models.Symbol("reply-with"))
            return {"source": source_of(pattern).replace("(text answer)", '"Unknown form."')}
        self.assertEqual(respond(invoke, self.directory, "test", "key", "Inspect this.", []), "Unknown form.")

    def test_working_edits_revisions_and_pinned_coder_input(self):
        from repo_views import pin_work

        project = self.directory / "project"
        project.mkdir()
        def git(*args):
            return subprocess.check_output(["git", "-C", project, *args], text=True).strip()

        git("init", "-q")
        git("config", "user.name", "Test")
        git("config", "user.email", "test@example.invalid")
        file = project / "source.hy"
        file.write_text("committed\n")
        (project / ".gitignore").write_text("private.py\n")
        git("add", ".")
        git("commit", "-qm", "Base")
        base = git("rev-parse", "HEAD")
        file.write_text("staged\n")
        git("add", "source.hy")
        file.write_text("working\n")
        (project / "draft.arti").write_text("(draft)\n")
        (project / "private.py").write_text("private\n")
        (project / "link.hy").symlink_to(project / "private.py")
        with patch("chat_inspection.project_root", project):
            self.assertIn('"working"', self.direct('(eval (source "source.hy" 1 1))'))
            self.assertIn('"committed"', self.direct('(eval (source "source.hy" 1 1 "HEAD"))', "old"))
            self.assertIn('+working', self.direct('(eval (diff "source.hy" 1 20))', "diff"))
            changes = self.direct("(eval (changes))", "changes")
            self.assertIn("draft.arti", changes)
            self.assertNotIn("private.py", changes)
            self.assertNotIn("link.hy", changes)
            with patch.dict("os.environ", XDG_STATE_HOME=str(self.directory / "state")):
                tip = pin_work(project, "articoder/test")
            self.assertEqual(git("show", tip + ":source.hy"), "working")
            self.assertEqual(git("show", ":source.hy"), "staged")
            self.assertEqual(git("rev-parse", "HEAD"), base)
            self.assertIn(tip, self.direct("(eval (revisions))", "revisions"))
            file.unlink()
            self.assertIn("-committed", self.direct('(eval (diff "source.hy" 1 20))', "deleted"))
            with self.assertRaises(ValueError):
                self.direct('(eval (source "link.hy" 1 1))', "link")

    def test_first_turn_discovers_board_and_reads_only_its_topic(self):
        from chat_capabilities import capabilities
        from contextlib import closing
        import mail_store
        from mail_store import open_mail
        send = getattr(mail_store, hy.mangle("send!"))
        from review_board import board, board_file, board_identity, desktop_reader

        project = self.directory / "project"
        subprocess.run(["git", "init", "-q", project], check=True)
        path = board_file(project, "fixture", create=False)
        with patch("chat_inspection.project_root", project):
            self.assertIn("(notices) (cursor 0)", self.direct("(inspect board)", "empty"))
            self.assertFalse(path.parent.exists())
            path = board_file(project, "fixture")
            with closing(open_mail(path, board_identity("fixture"))) as store, store:
                store.execute("INSERT INTO members VALUES (?,?)", (source_of(board), "writer@progp.test"))
                for i in range(7):
                    send(store, f"public-{i}", "writer@progp.test", board, hy.read(f'(issue "bug-{i}")'))
                send(store, "private", "writer@progp.test", "owner@progp.test", hy.read('(review "private text")'))
                other = hy.read('(topic "patches@progp.test" private)')
                store.execute("INSERT INTO members VALUES (?,?)", (source_of(other), "writer@progp.test"))
                send(store, "other", "writer@progp.test", other, hy.read('(issue "other topic")'))
            with self.assertRaisesRegex(ValueError, "membership required"):
                self.direct("(inspect board)", "denied")
            with closing(open_mail(path, board_identity("fixture"))) as store, store:
                store.execute("INSERT INTO members VALUES (?,?)", (source_of(board), desktop_reader))
            def model(policy, prompt):
                self.assertIn(source_of(capabilities(False)), prompt)
                self.assertNotIn('(code "goal")', prompt)
                if '(observations ' not in prompt:
                    return {"source": "(inspect board)"}
                self.assertIn("bug-6", prompt)
                self.assertNotIn("bug-1", prompt)
                self.assertNotIn("private text", prompt)
                self.assertNotIn("other topic", prompt)
                pattern, = turn_field(hy.read(prompt), hy.models.Symbol("reply-with"))
                return {"source": source_of(pattern).replace("(text answer)", '"The latest issue is bug-6."')}
            self.assertEqual(respond(model, self.directory, "fresh", "first", "What is on the board?", [],
                                     "fixture", False), "The latest issue is bug-6.")
            first = self.direct('(eval (read-since (topic "patches@progp.test" review) 0))', "first-page")
            self.assertIn("bug-0", first)
            self.assertIn("(cursor 5)", first)
            last = self.direct('(eval (read-since (topic "patches@progp.test" review) 5))', "next-page")
            self.assertIn("(cursor 7)", last)
            self.assertIn("bug-6", last)
            self.assertNotIn("private text", last)
            with self.assertRaises(ValueError):
                self.direct('(eval (read-since "owner@progp.test" 0))', "dm")
            with self.assertRaises(ValueError):
                self.direct('(eval (read-since (topic "patches@progp.test" private) 0))', "other")
