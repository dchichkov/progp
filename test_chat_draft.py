import os
from pathlib import Path
import tempfile
import unittest
from unittest.mock import patch

import hy
from agent_forms import source_of
from chat_agent import respond
from chat_coding import delegation_base
from chat_draft import directory, draft_action
from git_publish import git
from turn_forms import turn_field


class ChatDraftTest(unittest.TestCase):
    def setUp(self):
        temp = tempfile.TemporaryDirectory()
        self.addCleanup(temp.cleanup)
        root = Path(temp.name).resolve()
        self.repo = root / "repo"
        self.repo.mkdir()
        git(self.repo, "init", "--quiet")
        (self.repo / "value.py").write_text("value = 1\n")
        git(self.repo, "add", "value.py")
        git(self.repo, "-c", "user.email=test@example.com", "-c", "user.name=Test",
            "-c", "commit.gpgsign=false", "commit", "-qm", "Initial value")
        self.mail = root / "mail"
        for context in (patch("chat_coding.ROOT", self.repo), patch("chat_inspection.project_root", self.repo),
                        patch.dict(os.environ, XDG_STATE_HOME=str(root / "state"))):
            context.start()
            self.addCleanup(context.stop)

    def direct(self, event, message, *, thread="alpha", writable=True):
        return respond(None, self.mail, thread, event, message, [], "fixture", writable)

    def test_chat_edits_checks_and_continues_in_the_same_draft(self):
        prompts = []
        actions = iter(["(draft-open)", '(eval (source "value.py" 1 1 draft))',
                        '(draft-edit (replace "value.py" "1" "2"))',
                        '(draft-edit (create "test_value.py" "import unittest"))',
                        '(draft-check "test_value")'])
        def model(policy, prompt):
            prompts.append(prompt)
            action = next(actions, None)
            if action:
                return {"source": action}
            reply, = turn_field(hy.read(prompt), hy.models.Symbol("reply-with"))
            return {"source": source_of(reply).replace("(text answer)", '"Edited and checked."')}

        checked = {"tests": 1, "passed": True, "log": "OK"}
        with patch("chat_coding.start_coding") as launch, patch("chat_draft.check_project", return_value=checked) as check:
            args = self.mail, "alpha", "first", "Change the value and test it.", [], "fixture"
            self.assertEqual(respond(model, *args), "Edited and checked.")
            self.assertEqual(respond(None, *args), "Edited and checked.")
            checkout = directory("alpha") / "checkout"
            check.assert_called_once_with(checkout, ["test_value"])
            self.assertIn('(checked ', prompts[-1])
            self.assertIn('only when the operator explicitly asks to delegate', prompts[0])
            self.assertNotIn('(error ', prompts[-1])
            self.assertIn("edited", self.direct("next", '(draft-edit (replace "value.py" "2" "3"))'))
            self.assertIn("value = 3", self.direct("inspect", '(eval (source "value.py" 1 1 draft))', writable=False))
            launch.assert_not_called()
        self.assertEqual((self.repo / "value.py").read_text(), "value = 1\n")
        self.direct("open", "(draft-open)", thread="beta")
        self.assertIn("value = 1", self.direct("inspect", '(eval (source "value.py" 1 1 draft))', thread="beta"))

    def test_paginated_draft_inspections_get_the_draft_budget_without_opening_again(self):
        self.direct("open", "(draft-open)")
        checkout = directory("alpha") / "checkout"
        (checkout / "value.py").write_text("".join(f"# line {n}\n" for n in range(1, 81)))
        actions = iter(["(eval (changes draft))", '(eval (source "value.py" 1 100 draft))',
                        '(eval (source "value.py" 1 40 draft))', '(eval (source "value.py" 41 40 draft))'])
        def model(_, prompt):
            action = next(actions, None)
            if action:
                self.assertNotIn("# line 41", prompt)
                return {"source": action}
            self.assertIn("# line 80", prompt)
            self.assertIn("12 actions remain", prompt)
            reply, = turn_field(hy.read(prompt), hy.models.Symbol("reply-with"))
            return {"source": source_of(reply).replace("(text answer)", '"Inspected both pages."')}
        self.assertEqual(respond(model, self.mail, "alpha", "followup", "Check the draft.", [],
                                 "fixture", False), "Inspected both pages.")

    def test_delegation_snapshots_uncommitted_draft_and_respects_explicit_revision(self):
        (self.repo / "value.py").write_text("value = 2\n")
        self.direct("edit", '(draft-edit (replace "value.py" "2" "3"))')
        base = delegation_base("alpha", "articoder/chat-example", None)
        self.assertEqual(git(self.repo, "show", base + ":value.py"), "value = 3")
        self.assertEqual(git(self.repo, "show", "HEAD:value.py"), "value = 1")
        self.assertEqual((self.repo / "value.py").read_text(), "value = 2\n")
        self.assertEqual(delegation_base("alpha", "articoder/explicit", "HEAD"), git(self.repo, "rev-parse", "HEAD"))

    def test_readonly_rejections_and_recovery_do_not_duplicate_edits(self):
        for n, action in enumerate(("(draft-open)", '(draft-edit (create "t.py" "x"))', '(draft-check "test_one")')):
            with self.assertRaisesRegex(ValueError, "read-only"):
                self.direct(str(n), action, writable=False)
        self.assertFalse(directory("alpha").exists())
        self.direct("open", "(draft-open)")
        checkout = directory("alpha") / "checkout"
        (checkout / "linked.py").symlink_to(self.repo / "value.py")
        for name in ("../value.py", ".git/config", "linked.py"):
            with self.assertRaisesRegex(ValueError, "Invalid project edit path"):
                self.direct(name, f'(draft-edit (replace "{name}" "1" "2"))')
        with self.assertRaisesRegex(ValueError, "test module"):
            self.direct("bad-check", '(draft-check "test_absent")')
        action = '(draft-edit (replace "value.py" "1" "11"))'
        with patch.object(Path, "replace", side_effect=OSError("interrupted write")):
            with self.assertRaisesRegex(OSError, "interrupted write"):
                draft_action(action, "alpha", "test-step", True)
        draft_action(action, "alpha", "test-step", True)
        draft_action(action, "alpha", "test-step", True)
        with self.assertRaisesRegex(ValueError, "already edited"):
            draft_action('(draft-edit (replace "value.py" "11" "9"))', "alpha", "test-step", True)
        self.assertEqual((checkout / "value.py").read_text(), "value = 11\n")
