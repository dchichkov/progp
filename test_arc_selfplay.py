import json
from pathlib import Path
from tempfile import TemporaryDirectory
from unittest import TestCase
from contextlib import closing

from arc_sdk import observation
from arc_selfplay import Player, STORE, Trainer, evaluate_saved
from releases import open_store


ADAPTIVE = """
(defprog arc-policy [view memory]
  (let [row (get (get view "grid") 0)
        marks (filter (fn [x] (= (get row x) 9)) (range (len row)))]
    [[6 (get marks 0) 0] memory]))
"""

OVERFIT = """
(defprog arc-policy [view memory]
  [[6 1 0] memory])
"""


class World:
    def __init__(self, game, seed):
        self.game_id = game
        self.target = seed % 3 + 1
        self.grid = [[9 if x == self.target else 0 for x in range(8)]]

    def reset(self):
        return observation("NOT_FINISHED", 0, 1, [6], [self.grid])

    def step(self, move):
        correct = move == [6, self.target, 0]
        return observation("WIN" if correct else "GAME_OVER", int(correct), 1, [], [self.grid])


def worlds(task):
    return World(*task)


class ArcSelfPlayTests(TestCase):
    def test_checked_revision_evolves_on_training_then_replays_on_disjoint_validation(self):
        with TemporaryDirectory() as folder:
            state = Path(folder)
            player = Player(worlds, 4)
            training = [("seen", 0)]
            confirmation = [("seen", 1)]
            proposals = iter(["(defprog arc-policy [view memory] (unknown))", OVERFIT, ADAPTIVE])
            sent = []
            feedback = []

            def propose(incumbent, evidence, history, previous):
                sent.append([row["task"] for row in evidence])
                self.assertTrue(all(row["task"][0] == "seen" for revision in history for row in revision["trials"]))
                feedback.append(previous["error"] if previous else None)
                return next(proposals)

            with closing(open_store(state / STORE)) as db:
                trainer = Trainer(db, player, training, confirmation, propose)
                overfit = trainer.run(1)
                self.assertEqual(overfit["active_revision"], overfit["initial_revision"])
                improved = trainer.run(1)
                self.assertNotEqual(improved["active_revision"], improved["initial_revision"])
                self.assertEqual(improved["lineage"], [improved["active_revision"], improved["initial_revision"]])
                receipts = [json.loads(row[0]) for row in db.execute("SELECT receipt FROM arc_trials")]
                self.assertTrue(all(row["verified"] and row["task"][0] == "seen" for row in receipts))
                self.assertEqual(sent, [[["seen", 0]]] * 3)
                self.assertEqual(feedback, [None, "Unbound name: unknown", None])

            contents = (state / STORE).read_bytes()
            comparison = evaluate_saved(
                state, player, [improved["initial_revision"], improved["active_revision"]], [2]
            )
            old, new = (row["trials"] for row in comparison["revisions"])
            self.assertEqual({row["task"][0] for row in new}, {"ft09", "ls20"})
            self.assertTrue(all(row["state"] == "GAME_OVER" for row in old))
            self.assertTrue(all(row["state"] == "WIN" and row["steps"] == 1 and row["verified"] for row in new))
            self.assertEqual((state / STORE).read_bytes(), contents)

    def test_candidate_cannot_regress_another_training_game_or_win_on_a_tie(self):
        with TemporaryDirectory() as folder:
            state = Path(folder)
            player = Player(worlds, 4)
            with closing(open_store(state / STORE)) as db:
                trainer = Trainer(db, player, [("a", 0), ("b", 1)], [("a", 1), ("b", 2)], None)
                incumbent = trainer.run(0)
                root = trainer.space.load(incumbent["active_revision"])
                good = trainer.space.commit(ADAPTIVE, root)
                policies = trainer.evaluate(good, trainer.training, "training")
                worse = trainer.evaluate(root, trainer.training, "training")
                self.assertTrue(trainer.better(policies, worse))
                self.assertFalse(trainer.better(policies, policies))
                self.assertFalse(trainer.better([worse[0], policies[1]], policies))

    def test_policy_calls_a_checked_guest_inside_play_and_replays_the_effect(self):
        questions = []

        def assist(view, memory, question):
            questions.append((view, memory, question))
            return {"source": ADAPTIVE.replace("arc-policy", "arc-guest"), "usage": {"output_tokens": 25}}

        with TemporaryDirectory() as folder:
            player = Player(worlds, 4, assist, 1)
            with closing(open_store(Path(folder) / STORE)) as db:
                trainer = Trainer(db, player, [("seen", 0)], [("seen", 1)], None)
                baseline = trainer.run(0)
                parent = trainer.space.load(baseline["active_revision"])
                policy = trainer.space.commit(
                    '(defprog arc-policy [view memory] '
                    '(let [guest (consult "Read the marker" memory)] (guest view memory)))', parent,
                )
                receipt = player.trial(policy, ("unseen", 2))
                self.assertEqual(receipt["state"], "WIN")
                self.assertTrue(receipt["verified"])
                self.assertEqual(receipt["steps"], 1)
                self.assertEqual(len(questions), 1)  # Independent replay plays the actions without AI.
                self.assertEqual(questions[0][1:], ({}, "Read the marker"))
                self.assertNotIn("game_id", questions[0][0])
                self.assertEqual(receipt["consultations"][0]["usage"], {"output_tokens": 25})
