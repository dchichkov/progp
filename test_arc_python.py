"""Contract tests for Python ARC source, model turns and replay parity."""

from contextlib import closing
from pathlib import Path
from tempfile import TemporaryDirectory
import unittest
from unittest.mock import patch

import hy
from arc_selfplay import ArcModelBudget, Player, ROOT, Trainer, open_store, program_form, read_training_action
from pyprogp.arc_language import INSTRUCTIONS, live_proposer, live_worker, training_source
from pyprogp.syntax import definition, python_source
from test_arc_selfplay import worlds


class PythonArcTests(unittest.TestCase):
    def test_all_checked_programs_match_the_original_including_trained_policy(self):
        for path in ROOT.glob("arc-*.arti"):
            with self.subTest(name=path.stem):
                original = program_form(path.stem, "lisp")
                self.assertEqual(program_form(path.stem, "python"), original)
                self.assertEqual(definition(python_source(original)), original)

    def test_training_expressions_remain_checked_and_keep_auditable_actions(self):
        samples = """with_training_note("levels", "count", inspect_training("incumbent", "ar25", 0, [0],
                         checked("def measure(samples): return len(samples)")))"""
        reference = '(with-training-note "levels" "count" (inspect-training "incumbent" "ar25" 0 [0] (defprog measure [samples] (len samples))))'
        self.assertEqual(read_training_action(training_source(samples))[0], read_training_action(reference)[0])
        named = 'template_edit(capture("term") + 0, capture("term"))'
        self.assertEqual(training_source(named), '(template-edit (+ (? term) 0) (? term))')
        with self.assertRaises(ValueError):
            training_source("import os")

    def test_trainer_and_worker_receive_python_and_store_the_checked_reply(self):
        budget = ArcModelBudget(100_000, 16_000)
        with TemporaryDirectory() as tmp, closing(open_store(":memory:")) as db, patch("subscription.subscription_client") as client:
            provider = client.return_value
            provider.side_effect = [
                {"source": "def arc_worker(view, memory): return view['actions'][0]"},
                {"source": "inspect_training('incumbent', 'seen', 0, 0)"},
                {"source": "finish_round()"},
            ]
            work = live_worker(budget)
            reply = work({"grid_rows": [], "levels": 0}, "mapper", "one complete checked defprog", [])
            self.assertEqual(str(definition(reply["source"])[1]), "arc-worker")
            self.assertEqual(client.call_args.kwargs["instructions"], INSTRUCTIONS)
            worker_prompt = provider.call_args.args[1]
            self.assertIn("def arc_worker", worker_prompt)
            self.assertNotIn("defprog", worker_prompt)
            proposer = live_proposer(Path(tmp) / "calls.db", budget, 0, 0)
            player = Player(worlds, 3, language="python")
            trainer = Trainer(db, player, [("seen", 0)], [("seen", 1)], proposer)
            result = trainer.run(1, attempt_limit=2)
            self.assertEqual(result["initial_revision"], result["active_revision"])
            self.assertEqual([r[0] for r in db.execute("select source from arc_proposals order by id")],
                             ['(inspect-training "incumbent" "seen" 0 0)', '(finish-round)'])
            prompt = provider.call_args.args[1]
            self.assertIn("def arc_policy(view, memory):", prompt)
            self.assertIn("finish_round()", prompt)
            self.assertNotIn("(defprog", prompt)
