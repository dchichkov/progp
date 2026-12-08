import json
import sqlite3
from collections import Counter
from concurrent.futures import ThreadPoolExecutor
from contextvars import ContextVar
from itertools import count
from io import StringIO
from pathlib import Path
from tempfile import TemporaryDirectory
from threading import Barrier, Event
from unittest.mock import patch
from unittest import TestCase
from contextlib import closing

from arc_sdk import observation
from arc_selfplay import ArcModelBudget, Player, REQUEST_OUTPUT_RESERVATION, ROUTE, STORE, TRAIN, Trainer, evaluate_saved, live_worker, program
from arc_selfplay import analyze_samples, challenger_context, challenger_feedback, decision_after_clear, distances_to, grid_bands, incumbent_context, pixel_changes, points, read_training_action, region, run_starts, training_analyzer, training_evidence, training_observations, worker_result
from arc_selfplay import components, render_inspections
from prog_eval import read_form, read_prog
from prog_profile import profile_outer_bindings
from releases import open_store, replace_subtree
from run_budget import InsufficientTokens
from subscription import SubscriptionTimeout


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
    def test_component_geometry_uses_four_neighbors_and_absolute_clipped_coordinates(self):
        grid = [[1, 0, 1, 2], [1, 1, 1, 2], [0, 1], [1, 0, 2]]
        self.assertEqual(components(grid, -2, -1, 8, 6), [
            [1, 6, 0, 0, 2, 2], [0, 1, 1, 0, 1, 0], [2, 2, 3, 0, 3, 1],
            [0, 1, 0, 2, 0, 2], [1, 1, 0, 3, 0, 3], [0, 1, 1, 3, 1, 3],
            [2, 1, 2, 3, 2, 3],
        ])
        self.assertEqual(components(grid, 1, 2, 3, 2),
                         [[1, 1, 1, 2, 1, 2], [0, 1, 1, 3, 1, 3], [2, 1, 2, 3, 2, 3]])
        for rect in ((8, 8, 10, 10), (-5, -2, 1, 1), (0, 0, 0, 4)):
            self.assertEqual(components(grid, *rect), [])
        with self.assertRaisesRegex(ValueError, "pixel colors"):
            components([[16]], 0, 0, 1, 1)
        with self.assertRaisesRegex(ValueError, "up to 64"):
            components([[]] * 65, 0, 0, 1, 1)

    def test_proposal_headroom_accounts_for_both_token_limits_and_one_baseline_draw(self):
        from arc_selfplay import confirmation_headroom

        remaining = {"input": {"tokens-left": 160000}, "output": {"tokens-left": 14500}}
        usage = {"arc-trainer": {"calls": 4, "input_tokens": 80000, "output_tokens": 3200,
                                 "estimated_output_tokens": 800}}
        evidence = [{"reported_worker_tokens": {"input_tokens": 25000, "output_tokens": 10500}},
                    {"reported_worker_tokens": {"input_tokens": 15000, "output_tokens": 1000}}, {}]
        self.assertIn("about 3 more", confirmation_headroom(remaining, usage, evidence))
        remaining["input"]["tokens-left"] = 81000
        self.assertIn("about 2 more", confirmation_headroom(remaining, usage, evidence))
        remaining["input"]["tokens-left"] = 12000
        self.assertIn("about 0 more", confirmation_headroom(remaining, usage, evidence))
        self.assertEqual(confirmation_headroom(remaining, {}, evidence), "")

    def test_external_trace_reader_can_keep_its_snapshot_while_training_commits(self):
        from arc_selfplay import main

        with TemporaryDirectory() as folder:
            path = Path(folder) / STORE
            with closing(open_store(path)) as legacy:
                self.assertEqual(legacy.execute("PRAGMA journal_mode").fetchone(), ("delete",))
            args = ["arc_selfplay.py", "--state", folder, "--workers", "0", "--steps", "4", "train", "--rounds", "0"]
            with patch("sys.argv", args), patch("arc_selfplay.SDKWorlds", return_value=worlds), patch("sys.stdout", StringIO()):
                self.assertEqual(main(), 0)
            with (closing(sqlite3.connect(path.as_uri() + "?mode=ro", uri=True)) as reader,
                  closing(open_store(path)) as writer):
                writer.execute("PRAGMA busy_timeout=0")
                reader.execute("BEGIN")
                query = "SELECT COUNT(*) FROM arc_trials"
                before, = reader.execute(query).fetchone()
                trainer = Trainer(writer, Player(worlds, 4, probe_limit=16), [(g, 0) for g in TRAIN], [(g, 1) for g in TRAIN],
                                  None, color_check_steps=4)
                trainer.evaluate(trainer.bootstrap(), [(TRAIN[0], 0)], "training")
                self.assertEqual(reader.execute(query).fetchone(), (before,))
                reader.commit()
                self.assertEqual(reader.execute(query).fetchone(), (before + 1,))

    def test_policy_restart_uses_fresh_requested_workers_and_caches_verified_worker_free_runs(self):
        calls = []
        def worker(view, role, objective, evidence):
            calls.append(role)
            return {"source": ADAPTIVE.replace("arc-policy", "arc-worker")}
        with closing(open_store(":memory:")) as db:
            player = Player(worlds, 4, worker, 2, 2)
            trainer = Trainer(db, player, [("seen", 0)], [], None)
            base = trainer.bootstrap()
            policy = trainer.space.commit('''(defprog arc-policy [view memory]
                (let [w (get (delegate [["choice" "read the mark" []]]) 0)]
                  (if w (try-worker w view memory) [[6 0 0] memory])))''', base)
            trial, = trainer.evaluate(base, [("seen", 0)], "training")
            trial = trial | {"revision": policy.id}
            recorded = {(policy.id, ("seen", 0)): trial}
            def restart(plan):
                action = read_form(f'(probe-training "{policy.id}" "seen" 0 0 {plan})')
                return trainer.inspect_training(action, recorded)[0]["policy_restart"]
            self.assertEqual(restart('(policy 1)')["levels"], 0)
            used = trainer.restart_sdk.copy()
            self.assertEqual(restart('(policy 1 0)')["levels"], 0)
            self.assertEqual(used, trainer.restart_sdk)
            calls.clear()
            for _ in range(2):
                live = restart('(policy 1 1)')
                self.assertEqual((live["levels"], live["worker_count"], live["verified"]), (1, 1, True))
            self.assertEqual(calls, ["choice", "choice"])
            self.assertEqual(db.execute("SELECT count(*),count(cache_key) FROM arc_restart_trials").fetchone(), (3, 1))
            for plan in ('(policy 3)', '(policy 1 3)', '(policy 1 -1)'):
                with self.assertRaises(ValueError):
                    restart(plan)

    def test_multiple_grid_measurements_preserve_every_clipped_pixel(self):
        first = [[0, 3], [1, 10, 15], [2, 10, 15], [2], [1, 15]]
        second = [[], [4, 15], [6, 10, 15]]
        result = grid_bands([first, second], 1, 1, 4, 9)
        self.assertEqual(result, {"x": 1, "row_patterns": ["af", "", "f"],
                                  "frames": [[[1, 2, 0], [3, 3, 1], [4, 4, 2]], [[1, 1, 2], [2, 2, 0]]]})
        self.assertEqual(grid_bands([first], -3, -3, 4, 4)["row_patterns"], ["0"])
        self.assertEqual(grid_bands([first], 0, 9, 2, 2)["frames"], [[]])
        self.assertEqual(run_starts([3, 3, 1, 3]), [[0, 3], [2, 1], [3, 3]])
        self.assertEqual(run_starts([[1], [1], [1, 1], []]), [[0, [1]], [2, [1, 1]], [3, []]])
        self.assertEqual(run_starts([]), [])
        for grids in ([[]] * 33, [[[16]]], [[[-1]]], [[[True]]]):
            with self.assertRaises(ValueError):
                grid_bands(grids, 0, 0, 1, 1)
        with self.assertRaises(ValueError):
            run_starts([0] * 4097)

    def test_compare_decisions_after_paths_rejoin_at_different_move_numbers(self):
        def event(move, frame):
            return {"move": [move], "frame": frame}
        live = [event(2, "a"), event(2, "clear"), event(1, "same"), event(3, "wrong")]
        path = [event(1, "b"), event(1, "c"), event(3, "clear"), event(1, "same"), event(4, "new")]
        trial = {"trace": live, "levels": 1, "progress_steps": {"1": 2}}
        self.assertEqual(decision_after_clear(trial, path), {
            "level": 1, "incumbent_frame_at": 2, "probe_frame_at": 3, "incumbent_choice_at": 4, "probe_choice_at": 5,
            "incumbent_moves": [[3]], "probe_moves": [[4]]})
        self.assertIsNone(decision_after_clear(trial, path[:2]))
        self.assertIsNone(decision_after_clear(trial | {"progress_steps": {}}, path))

    def test_legacy_probe_paths_reveal_only_verified_progress_on_the_same_layout(self):
        class Corridor:
            def __init__(self, task):
                self.game_id = task[0]
                self.position = 0
            def reset(self):
                return observation("NOT_FINISHED", int(self.position >= 2), 2, [1, 2], [[[self.position]]])
            def step(self, move):
                self.position += int(move == [1])
                return self.reset()

        task = ("seen", 0)
        with closing(open_store(":memory:")) as db:
            player = Player(Corridor, 4, probe_limit=3)
            trainer = Trainer(db, player, [task], [], None)
            parent = trainer.bootstrap()
            active = trainer.space.commit('(defprog arc-policy [view memory] [[2] memory])', parent)
            trainer.space.authorize(ROUTE, active.program, trainer.suite, lambda _: True)
            trainer.space.activate(ROUTE, active, parent.id)
            trial, = trainer.evaluate(active, [task], "training")
            recorded = {("incumbent", task): trial}
            path = '(probe-training "incumbent" "seen" 0 '
            branches = []
            trainer.inspect_training(read_form(path + '0 [[[1] [1] [2]]])'), recorded, branches=branches)
            branch, identity, trace = branches[0]
            with db:
                for proposal, events in ((9, trace), (10, trace), (11, trace[:1] + [trace[-1]])):
                    db.execute("INSERT INTO arc_proposals(id,incumbent) VALUES (?,?)", (proposal, active.id))
                    db.execute("INSERT INTO arc_training_branches VALUES (?,?,?,?,?,?,?,?)",
                               (proposal, branch, *identity, json.dumps(events)))
            captured = []
            def propose(incumbent, evidence, history, previous):
                captured.append(training_evidence(evidence)[0]["verified_probe_clear"])
                return "(finish-round)"
            restarted = Trainer(db, player, [task], [], propose)
            report = restarted.run(1)
            self.assertEqual(report["active_revision"], active.id)
            finishes = captured[0].pop("policy_finishes")
            self.assertEqual(finishes, [{"start": 1, "move_limit": 1, "worker_limit": 0, "memory": "empty",
                                         "initial_levels": 0, "levels": 0, "verified": True, "moves": [[2]],
                                         "worker_count": 0, "path_moves": [[1]]}])
            self.assertEqual(captured, [{"level": 1, "action_number": 2, "proposal": 9, "branch": 0,
                                         "source_revision": active.id, "inspect": '(inspect-training "incumbent" "seen" 0 (clear 1 [0 1 2]))',
                                         "first_difference": {
                                             "action_number": 1, "incumbent_moves": [[2]] * 4, "probe_moves": [[1], [1]]}}])
            self.assertEqual(report["rounds"][0]["probe_progress_sdk_calls"], {"resets": 2, "replay_steps": 5})
            self.assertEqual(db.execute("SELECT count(*) FROM arc_scored_probe_paths").fetchone(), (2,))
            samples = restarted.inspect_training(read_form(captured[0]["inspect"]), recorded)
            self.assertEqual([(r["action_number"], r["move"], r["next_move"], r["clear_path"]) for r in samples],
                             [(0, None, [1], 1), (1, [1], [1], 1), (2, [1], None, 1)])
            by_source = read_form(captured[0]["inspect"].replace("incumbent", active.id))
            self.assertEqual(restarted.inspect_training(by_source, recorded), samples)
            with self.assertRaisesRegex(ValueError, "Inspect its decisions with") as repair:
                restarted.inspect_training(read_form(f'(inspect-training "{active.id}" "seen" 0 1)'), recorded)
            self.assertIn(captured[0]["inspect"], str(repair.exception))
            with self.assertRaisesRegex(ValueError, "No verified practice probe path"):
                restarted.inspect_training(read_form(captured[0]["inspect"].replace("incumbent", "unrelated")), recorded)
            alternative, = restarted.inspect_training(read_form(path + '(clear 1 1) [[[2]]])'), recorded)
            self.assertEqual(alternative["result"][0]["levels"], 0)
            first_usage = restarted.restart_sdk.copy()
            rerun, = restarted.inspect_training(read_form(path + '(clear 1 1) (policy 1))'), recorded)
            self.assertEqual(rerun["policy_restart"]["moves"], [[2]])
            self.assertEqual(restarted.restart_sdk, first_usage)
            self.assertEqual(report["rounds"][0]["policy_restart_sdk_calls"], {"resets": 2, "replay_steps": 2,
                                                                                "steps_after_restart": 2})
            for changed in ({"game_id": "other"}, {"initial": "other"}, {"task": ("seen", 1)}, {"levels": 1}):
                self.assertIsNone(restarted.better_probe_clear(trial | changed))
            self.assertTrue(all(json.loads(raw)["levels"] == 0 for raw, in db.execute("SELECT receipt FROM arc_trials")))

    def test_checked_policy_edits_can_be_tried_from_one_practice_position_before_submission(self):
        task = ("seen", 0)
        with closing(open_store(":memory:")) as db:
            trainer = Trainer(db, Player(worlds, 4, probe_limit=2), [task], [("seen", 1)], None)
            parent = trainer.bootstrap()
            policy = trainer.space.commit('(defprog arc-policy [view memory] [[6 0 0] memory])', parent)
            trainer.space.authorize(ROUTE, policy.program, trainer.suite, lambda _: True)
            trainer.space.activate(ROUTE, policy, parent.id)
            trial, = trainer.evaluate(policy, [task], "training")
            recorded = {("incumbent", task): trial}
            def try_policy(plan):
                form = read_form('(probe-training "incumbent" "seen" 0 0 ' + plan + ')')
                return trainer.inspect_training(form, recorded)[0]
            baseline = try_policy('(policy 1)')["policy_restart"]
            edit = '(template-edit [6 0 0] [6 1 0])'
            result = try_policy(f'(policy 1 {edit})')
            self.assertEqual((baseline["levels"], result["policy_restart"]["levels"]), (0, 1))
            self.assertTrue(result["policy_restart"]["verified"])
            self.assertEqual(result["policy_restart"]["worker_count"], 0)
            self.assertEqual(trainer.space.active(ROUTE, policy.program).id, policy.id)
            self.assertEqual(db.execute("SELECT count(*) FROM arc_trials").fetchone()[0],
                             trainer.trials)
            self.assertEqual(trainer.trials, 2)  # One bootstrap trial and one ordinary training trial.
            self.assertEqual(trainer.revise_training(policy, read_form(
                f'(revise-training "incumbent" {edit})'), {}).id, result["edited_revision"])
            before = trainer.restart_sdk.copy()
            self.assertEqual(try_policy(f'(policy 1 0 {edit})'), result)
            self.assertEqual(trainer.restart_sdk, before)
            with self.assertRaisesRegex(ValueError, "up to eight"):
                try_policy('(policy 1 (unknown))')

    def test_submitting_a_saved_practice_edit_runs_full_comparison_and_checks_its_parent(self):
        task = ("seen", 0)
        with closing(open_store(":memory:")) as db:
            def new_trainer(propose):
                return Trainer(db, Player(worlds, 4, probe_limit=2), [task], [("seen", 1)], propose)
            trainer = new_trainer(None)
            parent = trainer.bootstrap()
            original = trainer.space.commit('(defprog arc-policy [view memory] [[6 0 0] memory])', parent)
            trainer.space.authorize(ROUTE, original.program, trainer.suite, lambda _: True)
            trainer.space.activate(ROUTE, original, parent.id)
            probe = ('(probe-training "incumbent" "seen" 0 0 (policy 1 (template-edit [6 0 0] '
                     '[6 (get (get (points (get view "grid") 9) 0) 0) 0])))')
            receipts = []
            def rehearse(incumbent, evidence, history, previous):
                if previous:
                    receipts.append(previous["inspections"][-1])
                    return "(finish-round)"
                return probe
            trainer.propose = rehearse
            self.assertEqual(trainer.run(1)["active_revision"], original.id)
            receipt, = receipts
            replayed = new_trainer(lambda *_: receipt["submit"]).run(1)
            self.assertEqual(replayed["active_revision"], receipt["edited_revision"])
            self.assertEqual(replayed["trials"], 4)
            self.assertEqual(replayed["rounds"][0]["policy_restart_sdk_calls"], {})
            def stale(incumbent, evidence, history, previous):
                if previous is None:
                    return receipt["submit"]
                self.assertIn("current incumbent", previous["error"])
                return "(finish-round)"
            self.assertEqual(new_trainer(stale).run(1)["active_revision"], receipt["edited_revision"])

    def test_terminal_probe_discovery_survives_failed_analysis_and_restart(self):
        task = ("seen", 0)
        for experiment in ('[[[6 1 0]]] (defprog broken [samples] (get [] 99))',
                           '(defprog branch [root] (let [child (try-move 0 [6 1 0])] (get [] 99)))'):
            with self.subTest(experiment=experiment), closing(open_store(":memory:")) as db:
                requests = iter(['(probe-training "incumbent" "seen" 0 0 ' + experiment + ')', '(finish-round)'])
                trainer = Trainer(db, Player(worlds, 1, probe_limit=1), [task], [], lambda *_: next(requests))
                trainer.run(1)
                self.assertTrue(db.execute("SELECT error FROM arc_proposals ORDER BY id LIMIT 1").fetchone()[0])
                self.assertEqual(db.execute("SELECT count(*) FROM arc_training_branches").fetchone(), (0,))
                self.assertEqual(db.execute("SELECT level,steps FROM arc_probe_clears").fetchall(), [(1, 1)])
                trial = json.loads(db.execute("SELECT receipt FROM arc_trials LIMIT 1").fetchone()[0])
                restarted = Trainer(db, Player(worlds, 1, probe_limit=1), [task], [], None)
                result, = restarted.inspect_training(read_form('(inspect-training "incumbent" "seen" 0 (clear 1 1))'),
                                                     {("incumbent", task): trial})
                self.assertEqual(result["view"]["state"], "WIN")

    def test_practice_experiments_return_source_and_results_in_one_turn(self):
        task = ("seen", 0)
        with closing(open_store(":memory:")) as db:
            actions = iter([
                '(with-training-note "choice" "Read selection." (inspect-training "incumbent" "seen" 0 [0 1] (bindings ["marks"])))',
                '(probe-training "incumbent" "seen" 0 0 [[[6 1 0]]] (defprog score [samples] (len samples)) (bindings ["row" "row"]))',
                '(inspect-training "incumbent" "seen" 0 0 (bindings []))',
                '(finish-round)',
            ])
            feedback = []
            def propose(incumbent, rows, history, previous):
                if previous:
                    feedback.append((previous, incumbent_context(incumbent, previous)))
                return next(actions)
            trainer = Trainer(db, Player(worlds, 4, probe_limit=1), [task], [], propose)
            parent = trainer.bootstrap()
            policy = trainer.space.commit(ADAPTIVE, parent)
            trainer.space.authorize(ROUTE, policy.program, trainer.suite, lambda _: True)
            trainer.space.activate(ROUTE, policy, parent.id)
            trainer.run(1, ArcModelBudget(100_000, 10_000))
            (frames, source), (probe, _), (invalid, _) = feedback
            self.assertEqual([r["action_number"] for r in frames["inspections"]], [0, 1])
            self.assertEqual(frames["incumbent_bindings"], ["marks"])
            self.assertIn("marks (filter", source)
            self.assertEqual(probe["incumbent_bindings"], ["row"])
            self.assertEqual(probe["inspections"][-1]["result"], 2)
            self.assertIn("nonempty vector", invalid["error"])
            self.assertEqual(trainer.inspection_sdk, {"resets": 2, "replay_steps": 1, "branch_steps": 1})

    def test_extended_inspections_can_recover_exact_incumbent_bindings_and_full_source(self):
        padding = "x" * 9000
        bindings = " ".join(f"b{i} {i}" for i in range(10))
        policy = f'(defprog arc-policy [view memory] (let [{bindings} padding "{padding}" action [6 1 0]] [action memory]))'
        with closing(open_store(":memory:")) as db:
            calls = count()
            def propose(incumbent, evidence, history, previous):
                context = incumbent_context(incumbent, previous)
                match next(calls):
                    case 0 | 1:
                        self.assertEqual(context, "Incumbent:\n" + incumbent.source)
                        return '(inspect-training "incumbent" "seen" 0 0)'
                    case 2:
                        self.assertIn("padding action", context)
                        self.assertNotIn(padding, context)
                        selected = ["action", *(f"b{i}" for i in range(10)), "action", "missing"]
                        return '(inspect-training "incumbent" [' + ' '.join(map(json.dumps, selected)) + '])'
                    case 3:
                        self.assertIn("action [6 1 0]", context)
                        self.assertEqual(context.count("\naction [6 1 0]"), 1)
                        for i in range(10):
                            self.assertIn(f"\nb{i} {i}", context)
                        self.assertIn('Unknown outer binding names: ["missing"]', context)
                        self.assertNotIn(padding, context)
                        return f'(inspect-training "{incumbent.id}")'
                    case 4:
                        self.assertEqual(context, "Incumbent:\n" + incumbent.source)
                        return '(inspect-training "incumbent" "seen" 0 99)'
                    case 5:
                        self.assertIn("Action number", previous["error"])
                        self.assertIn("outer let bindings", context)
                        self.assertNotIn(padding, context)
                        return '(template-edit absent-binding 17)'
                    case _:
                        self.assertTrue(previous["error"])
                        self.assertEqual(context, "Incumbent:\n" + incumbent.source)
                        return "(finish-round)"
            trainer = Trainer(db, Player(worlds, 4), [("seen", 0)], [], propose)
            parent = trainer.bootstrap()
            active = trainer.space.commit(policy, parent)
            trainer.space.authorize(ROUTE, active.program, trainer.suite, lambda _: True)
            trainer.space.activate(ROUTE, active, parent.id)
            report = trainer.run(1, ArcModelBudget(100000, 10000))
            self.assertEqual(report["active_revision"], active.id)
            self.assertEqual(report["rounds"][0]["inspection_sdk"], {"resets": 1})
            self.assertEqual(report["rounds"][0]["inspection_cached_frames"], 1)

    def test_cached_inspections_require_the_same_public_path_and_do_not_supply_live_probes(self):
        task = ("seen", 0)
        with closing(open_store(":memory:")) as db:
            trainer = Trainer(db, Player(worlds, 4, probe_limit=1), [task], [], None)
            trial, = trainer.evaluate(trainer.bootstrap(), [task], "training")
            recordings = {("incumbent", task): trial}
            usage = Counter()
            trainer.inspect_training(read_form('(inspect-training "incumbent" "seen" 0 1)'), recordings, usage)
            read = read_form('(inspect-training "incumbent" "seen" 0 0 (defprog pixels [s] (get (get (get s 0) "view") "grid")))')
            original = trainer.inspect_training(read, recordings, usage)
            original[0]["result"][0][0] = 99
            self.assertEqual(trainer.inspect_training(read, recordings, usage)[0]["result"][0][0], 0)
            keys = read_form('(inspect-training "incumbent" "seen" 0 0 (defprog keys [s] (map (fn [k] k) (get (get s 0) "view"))))')
            self.assertEqual(trainer.inspect_training(keys, recordings, usage)[0]["result"], list(worlds(task).reset()))
            self.assertEqual(usage, {"resets": 1, "replay_steps": 1})
            trainer.inspect_training(read_form('(probe-training "incumbent" "seen" 0 0 [[[6 1 0]]])'), recordings, usage)
            self.assertEqual(usage, {"resets": 2, "replay_steps": 1, "branch_steps": 1})
            changed = dict(trial, trace=[trial["trace"][0] | {"frame": "wrong"}])
            with self.assertRaisesRegex(ValueError, "could not be reproduced"):
                trainer.inspect_training(read_form('(inspect-training "incumbent" "seen" 0 1)'),
                                         {("incumbent", task): changed}, usage)
            self.assertEqual(len(trainer.inspection_frames), 2)
            for field in ("initial", "game_id"):
                with self.assertRaisesRegex(ValueError, "could not be reproduced"):
                    trainer.inspect_training(read, {("incumbent", task): trial | {field: "different"}}, usage)

    def test_deployed_level_history_uses_only_verified_matching_practice_episodes(self):
        task = ("seen", 0)
        with closing(open_store(":memory:")) as db:
            trainer = Trainer(db, Player(worlds, 4), [task], [], None)
            base = trainer.bootstrap()
            first, = trainer.evaluate(base, [task], "training")
            for source in (OVERFIT, ADAPTIVE):
                incumbent = trainer.space.active(ROUTE, base.program)
                policy = trainer.space.commit(source, incumbent)
                trainer.space.authorize(ROUTE, base.program, trainer.suite, lambda _: True)
                trainer.space.activate(ROUTE, policy, incumbent.id)
                trainer.evaluate(policy, [task], "training")
            for stage, overrides in (("confirmation", {}), ("training", {"verified": False}),
                                     ("training", {"worker_limit": 99}), ("training", {"initial": "different"}),
                                     ("training", {"game_id": "different"}), ("training", {"task": ["seen", 1]})):
                row = first | overrides | {"levels": 99}
                with db:
                    db.execute("INSERT INTO arc_trials(stage,revision,receipt) VALUES (?,?,?)",
                               (stage, base.id, json.dumps(row)))
            observed = []
            def propose(incumbent, evidence, history, previous):
                observed.append(training_evidence(evidence)[0]["prior_deployed_levels"])
                return "(finish-round)"
            trainer.propose = propose
            trainer.run(1)
            self.assertEqual(observed, [[0, 1]])
            self.assertNotIn("prior_deployed_levels", json.loads(db.execute(
                "SELECT receipt FROM arc_trials ORDER BY id DESC LIMIT 1").fetchone()[0]))

    def test_training_worker_limit_replays_exact_replies_without_live_calls(self):
        calls = []
        def work(view, role, objective, evidence):
            calls.append((role, evidence))
            return {"source": "(defprog arc-worker [view memory] [6 1 0])"}
        base = """(defprog arc-policy [view memory]
          (let [team (delegate [["target" "move" []] ["check" "check move" []]])
                worker (get team 0)]
            [(if worker (worker view memory) [6 0 0]) memory]))"""
        attempts = count()
        with closing(open_store(":memory:")) as db:
            task = ("seen", 0)
            trainer = Trainer(db, Player(worlds, 3, work, 2), [task], [], None)
            parent = trainer.bootstrap()
            policy = trainer.space.commit(base, parent)
            trainer.space.authorize(ROUTE, policy.program, "fixture", lambda _: True)
            trainer.space.activate(ROUTE, policy, parent.id)
            def propose(incumbent, evidence, history, previous):
                match next(attempts):
                    case 0:
                        return '(test-workers "incumbent" "seen" 0 1)'
                    case 1:
                        score = previous["inspections"][-1]
                        self.assertEqual((score["recorded"]["levels"], score["alternate"]["levels"]), (1, 1))
                        self.assertEqual(score["alternate"]["worker_count"], 1)
                        return f'(test-workers "{policy.id}" "seen" 0 0)'
                    case _:
                        score = previous["inspections"][-1]
                        self.assertEqual((score["alternate"]["levels"], score["alternate"]["worker_count"]), (0, 0))
                        return "(finish-round)"
            trainer.propose = propose
            report = trainer.run(1)
            self.assertEqual(report["active_revision"], policy.id)
            self.assertEqual(len(calls), 2)
            self.assertEqual(report["rounds"][0]["worker_limit_sdk_calls"]["verification_steps"], 2)
            self.assertEqual(db.execute("SELECT COUNT(*) FROM arc_worker_limit_trials").fetchone()[0], 2)
            conditional = trainer.space.commit(base.replace('"move" []', '"move" (get view "workers_left")'), parent)
            trial = trainer.player.trial(conditional, task)
            saved = {("incumbent", task): trial}
            study = read_form('(test-workers "incumbent" "seen" 0 1)')
            result, (_, alternate) = trainer.compare_workers(study, saved)
            self.assertIn("No recorded reply", result[0]["unavailable"])
            self.assertNotIn("alternate", result[0])
            self.assertFalse(alternate["verified"])
            self.assertEqual(len(calls), 4)
            with self.assertRaisesRegex(ValueError, "verified training episode"):
                trainer.compare_workers(read_form('(test-workers "incumbent" "held" 2 1)'), saved)
            with self.assertRaisesRegex(ValueError, "recorded episode allowance"):
                trainer.compare_workers(read_form('(test-workers "incumbent" "seen" 0 3)'), saved)

    def test_decision_inspection_replays_memory_public_frames_and_exact_recorded_workers(self):
        class SequenceWorld(World):
            def step(self, move):
                self.grid = [[self.grid[0][0] + 1]]
                return observation("NOT_FINISHED", 0, 1, [6], [self.grid])

        calls = []
        def worker(view, role, task, evidence):
            calls.append(role)
            return {"source": "(defprog arc-worker [view memory] 7)"}
        policy = '''(defprog arc-policy [view memory]
          (let [n (lookup memory "n" 0) team (if (= n 0) (delegate [["read" "read a counter" []]]) [])
                inc (if team (try-worker (get team 0) view memory) 1)]
            [[6 0 0] (put memory "n" (+ n inc))]))'''
        measure = '''(defprog report [samples] (map (fn [s]
          [(get s "action_number") (get s "move") (get (get (get (get s "view") "grid") 0) 0)
           (lookup (get s "memory_before") "n" 0) (get (get s "memory_after") "n")]) samples))'''
        with closing(open_store(":memory:")) as db:
            player = Player(lambda task: SequenceWorld(*task), 5, worker, 1)
            trainer = Trainer(db, player, [("seen", 0)], [], None)
            revision = trainer.space.commit(policy, trainer.bootstrap())
            trial = player.trial(revision, ("seen", 0))
            request = read_form(f'(inspect-training "incumbent" "seen" 0 (decisions [3 1 3]) {measure})')
            saved = {("incumbent", ("seen", 0)): trial}
            usage = Counter()
            result, = trainer.inspect_training(request, saved, usage)
            self.assertEqual(result["decisions"], [3, 1])
            self.assertEqual(result["result"], [[3, [6, 0, 0], 2, 8, 9], [1, [6, 0, 0], 0, 0, 7]])
            self.assertEqual(calls, ["read"])
            self.assertEqual(usage, {"resets": 2, "replay_steps": 6})
            selection = '(decisions [3 1] ["n" "inc" "team"])'
            summary = '(defprog report [samples] (map (fn [s] (get s "bindings")) samples))'
            inspect = read_form(f'(inspect-training "incumbent" "seen" 0 {selection} {summary})')
            values, = trainer.inspect_training(inspect, saved)
            self.assertEqual(values["result"],
                             [{"n": {"value": 8}, "inc": {"value": 1}, "team": {"value": []}},
                              {"n": {"value": 0}, "inc": {"value": 7}, "team": {"type": "vector", "length": 1}}])
            bad_trace = [dict(event) for event in trial["trace"]]
            bad_trace[1]["fuel"] += 1
            with self.assertRaisesRegex(ValueError, "could not be reproduced"):
                trainer.inspect_training(inspect, {("incumbent", ("seen", 0)): trial | {"trace": bad_trace}})
            with self.assertRaisesRegex(ValueError, "Unknown outer let bindings: missing"):
                trainer.inspect_training(read_form(f'(inspect-training "incumbent" "seen" 0 '
                                                   f'(decisions 1 ["missing"]) {summary})'), saved)
            for change, error in (({"workers": []}, "No recorded reply"), ({"initial": "changed"}, "could not be reproduced"),
                                  ({"verified": False}, "verified training episode")):
                with self.subTest(change=list(change)), self.assertRaisesRegex(ValueError, error):
                    trainer.inspect_training(request, {("incumbent", ("seen", 0)): trial | change})
            for positions in ("[]", "0", "6"):
                with self.subTest(positions=positions), self.assertRaisesRegex(ValueError, "numbered from 1"):
                    trainer.inspect_training(read_form(f'(inspect-training "incumbent" "seen" 0 (decisions {positions}) {measure})'), saved)
            self.assertEqual(calls, ["read"])

    def test_practice_color_feedback_is_paired_worker_free_and_reused_after_restart(self):
        class Colors:
            def __init__(self, task):
                self.game_id = task[0]
            def reset(self):
                return observation("NOT_FINISHED", 0, 1, [6], [[[9, 9, 1, 0]]])
            def step(self, move):
                won = move == [6, 0, 0]
                return observation("WIN" if won else "GAME_OVER", int(won), 1, [], [[[9, 9, 1, 0]]])
        calls = []
        def worker(*args):
            calls.append(args[1])
            return {"source": "(defprog arc-worker [view memory] [])"}
        policy = '''(defprog arc-policy [view memory]
          (let [team (delegate [["check" "Check the mark." []]])
                p (get (points (get view "grid") 9) 0)] [[6 (get p 0) (get p 1)] memory]))'''
        def propose(incumbent, evidence, history, previous):
            check = training_evidence(evidence)[0]["practice_color_check"]
            self.assertEqual((check["swapped_colors"], check["move_limit"], check["worker_limit"]), ([9, 1], 4, 0))
            self.assertEqual((check["original"]["levels"], check["swapped"]["levels"]), (1, 0))
            self.assertEqual(check["first_changed_move"], {"move_number": 1, "original": [6, 0, 0], "swapped": [6, 2, 0]})
            self.assertEqual(check["with_workers"], {"levels": 1, "moves": 1, "last_clear": 1,
                                                     "worker_count": 1, "hired_after_last_clear": 0})
            # The control has a four-move allowance. Ignore later clears and hires in a longer baseline.
            extended = evidence[0] | {"progress_steps": {"1": 1, "2": 5}, "steps": 6,
                                      "workers": [{"step": step, "role": "search"} for step in (0, 1, 3, 4)]}
            limited = training_evidence([extended])[0]["practice_color_check"]["with_workers"]
            self.assertEqual(limited, {"levels": 1, "moves": 4, "last_clear": 1,
                                       "worker_count": 3, "hired_after_last_clear": 2})
            return "(finish-round)"
        with TemporaryDirectory() as folder:
            for i in range(2):
                with closing(open_store(Path(folder) / STORE)) as db:
                    trainer = Trainer(db, Player(Colors, 4, worker, 1), [("seen", 0)], [], propose, color_check_steps=128)
                    if i == 0:
                        parent = trainer.bootstrap()
                        deployed = trainer.space.commit(policy, parent)
                        trainer.space.authorize(ROUTE, deployed.program, trainer.suite, lambda _: True)
                        trainer.space.activate(ROUTE, deployed, parent.id)
                    report = trainer.run(1)
                    self.assertEqual(report["active_revision"], deployed.id)
                    sdk = report["rounds"][0]["color_check_sdk_calls"]
                    self.assertEqual(sdk.get("verification_steps", 0), 2 if i == 0 else 0)
                    receipts, = db.execute("SELECT control,recolored FROM arc_color_checks").fetchall()
                    self.assertTrue(all(r["verified"] and not r["workers"] and r["task"] == ["seen", 0]
                                        for r in map(json.loads, receipts)))
                    self.assertEqual(len(calls), i + 1)
                    trial = json.loads(db.execute("SELECT receipt FROM arc_trials WHERE stage='training' ORDER BY id DESC").fetchone()[0])
                    usage = Counter()
                    measure = ('(defprog compare [ss] (map (fn [s] [(get s "case") (get s "next_move") '
                               '(get (get (get s "view") "grid") 0)]) ss))')
                    request = read_form(f'(inspect-training "incumbent" "seen" 0 "color-choice" {measure})')
                    evidence = {("incumbent", ("seen", 0)): trial}
                    compared, = trainer.inspect_training(request, evidence, usage)
                    self.assertEqual(compared["result"], [["original", [6, 0, 0], [9, 9, 1, 0]],
                                                          ["swapped", [6, 2, 0], [1, 1, 9, 0]]])
                    self.assertEqual(usage, {"resets": 1})
                    if i == 0:
                        with db:
                            db.execute("UPDATE arc_color_checks SET summary=json_remove(summary,'$.first_changed_move')")
                    else:
                        with db:
                            db.execute("UPDATE arc_color_checks SET recolored=json_set(recolored,'$.initial','different')")
                        with self.assertRaisesRegex(ValueError, "recolored practice observation"):
                            trainer.inspect_training(request, evidence)

    def test_color_comparisons_are_verified_training_only_and_cannot_promote(self):
        palette = "[0 9 2 3 4 5 6 7 8 1 10 11 12 13 14 15]"
        request = f'(test-palette "incumbent" "seen" 0 {palette} 4 0)'
        calls = count()
        def propose(incumbent, evidence, history, previous):
            if next(calls) == 0:
                return request
            summary = previous["inspections"][-1]
            self.assertEqual((summary["control"]["levels"], summary["recolored"]["levels"]), (0, 1))
            self.assertTrue(summary["control"]["verified"] and summary["recolored"]["verified"])
            return "(finish-round)"
        source = '''(defprog arc-policy [view memory]
          (let [marks (points (get view "grid") 1) x (if marks (get (get marks 0) 0) 0)]
            [[6 x 0] memory]))'''
        with TemporaryDirectory() as folder, closing(open_store(Path(folder) / STORE)) as db:
            trainer = Trainer(db, Player(worlds, 4), [("seen", 0)], [("seen", 1)], propose)
            base = trainer.bootstrap()
            policy = trainer.space.commit(source, base)
            trainer.space.authorize(ROUTE, policy.program, "fixture", lambda r: True)
            trainer.space.activate(ROUTE, policy, base.id)
            result = trainer.run(1)
            self.assertEqual(result["active_revision"], policy.id)
            self.assertEqual(result["rounds"][0]["palette_sdk_calls"],
                             {"live_resets": 2, "live_steps": 2, "verification_resets": 2, "verification_steps": 2})
            control, recolored = map(json.loads, db.execute("SELECT control,recolored FROM arc_palette_trials").fetchone())
            self.assertNotEqual(control["initial"], recolored["initial"])
            self.assertEqual(control["game_id"], recolored["game_id"])
            recorded = {("incumbent", ("seen", 0)): control}
            with self.assertRaisesRegex(ValueError, "No matching training episode"):
                trainer.compare_palette(read_form(request.replace('"seen"', '"unseen"')), recorded)
            with self.assertRaisesRegex(ValueError, "each integer"):
                trainer.compare_palette(read_form(request.replace("14 15]", "14 14]")), recorded)
            with self.assertRaisesRegex(ValueError, "workers per"):
                trainer.compare_palette(read_form(request.replace("4 0)", "4 1)")), recorded)
            with self.assertRaisesRegex(ValueError, "layout could not be reproduced"):
                trainer.compare_palette(read_form(request), {("incumbent", ("seen", 0)): control | {"initial": "changed"}})

    def test_color_comparison_restarts_at_a_verified_position_with_fresh_memory(self):
        class TwoLevels:
            def __init__(self, task):
                self.game_id = task[0]
            def reset(self):
                self.moves = 0
                return observation("NOT_FINISHED", 0, 2, [6], [[[9, 1]]])
            def step(self, move):
                self.moves += 1
                if self.moves == 1:
                    return observation("NOT_FINISHED", 1, 2, [6], [[[1, 9]]])
                won = move == [6, 1, 0]
                return observation("WIN" if won else "GAME_OVER", 1 + won, 2, [], [[[1, 9]]])

        with closing(open_store(":memory:")) as db:
            task = ("seen", 0)
            trainer = Trainer(db, Player(TwoLevels, 4), [task], [], None)
            policy = trainer.space.commit(ADAPTIVE, trainer.bootstrap())
            row, = trainer.evaluate(policy, [task], "training")
            records = {("incumbent", task): row}
            source = '(test-palette "incumbent" "seen" 0 [0 9 2 3 4 5 6 7 8 1 10 11 12 13 14 15] 1 0 (from 1))'
            (result,), (_, control, recolored) = trainer.compare_palette(read_form(source), records)
            self.assertEqual([r["levels"] for r in (control, recolored)], [2, 1])
            self.assertTrue(all(r["verified"] and r["practice_from"] == 1 for r in (control, recolored)))
            self.assertEqual(result["first_changed_move"], {"move_number": 1, "original": [6, 1, 0], "swapped": [6, 0, 0]})
            self.assertEqual(trainer.palette_sdk["position_replay_steps"], 4)
            for invalid in (source.replace("(from 1)", "(from 5)"), source.replace("1 0 (from", "4 0 (from")):
                with self.assertRaises(ValueError):
                    trainer.compare_palette(read_form(invalid), records)
            corrupted = row | {"trace": [row["trace"][0] | {"frame": "changed"}, *row["trace"][1:]]}
            with self.assertRaisesRegex(ValueError, "could not be reproduced"):
                trainer.compare_palette(read_form(source), {("incumbent", task): corrupted})

    def test_color_comparison_workers_see_the_displayed_frame_and_share_identical_requests(self):
        calls = []
        def worker(view, role, objective, evidence):
            calls.append(view["grid_rows"])
            return {"source": "(defprog arc-worker [view memory] [[6 1 0] memory])"}
        player = Player(worlds, 4, worker, 1)
        with closing(open_store(":memory:")) as db:
            trainer = Trainer(db, player, [("seen", 0)], [], None)
            policy = trainer.space.commit('''(defprog arc-policy [view memory]
              (let [parts (delegate [["target" "Choose a move" []]])] ((get parts 0) view memory)))''')
            trial = player.trial(policy, ("seen", 0))
            recorded = {("incumbent", ("seen", 0)): trial}
            for palette, count in ((list(range(16)), 1), ([0, 9, 2, 3, 4, 5, 6, 7, 8, 1, 10, 11, 12, 13, 14, 15], 2)):
                calls.clear()
                colors = " ".join(map(str, palette))
                _, (_, control, recolored) = trainer.compare_palette(
                    read_form(f'(test-palette "incumbent" "seen" 0 [{colors}] 4 1)'), recorded)
                self.assertTrue(control["verified"] and recolored["verified"])
                self.assertEqual(len(calls), count)
                self.assertEqual(recolored["workers"][0].get("paired_reply", False), count == 1)
                if count == 2:
                    self.assertNotEqual(calls[0], calls[1])

    def test_related_edits_repair_a_listed_challenger_as_one_checked_child(self):
        calls = count()
        def propose(incumbent, evidence, history, previous):
            match next(calls):
                case 0:
                    return '(defprog arc-policy [view memory] (let [position 2] [[6 position 0] memory]))'
                case 1:
                    self.assertIn("did not show a verified improvement", previous["error"])
                    challenger = previous["revision"].id
                    self.assertEqual(history[0]["revision"], challenger)
                    return (f'(revise-training "{challenger}" '
                            '(template-edit [position 2] [coords (get (points (get view "grid") 9) 0)]) '
                            '(template-edit [6 position 0] [6 (get coords 0) 0]))')
                case _:
                    self.fail("Unexpected proposal")
        with TemporaryDirectory() as folder, closing(open_store(Path(folder) / STORE)) as db:
            trainer = Trainer(db, Player(worlds, 4), [("seen", 0)], [("seen", 1)], propose)
            result = trainer.run(1)
            winner = trainer.space.load(result["active_revision"])
            self.assertEqual(winner.parent, result["initial_revision"])
            self.assertEqual(db.execute("SELECT COUNT(*) FROM revisions").fetchone()[0], 3)
            self.assertEqual(len(result["lineage"]), 2)
            self.assertTrue(trainer.player.trial(winner, ("fresh", 2))["verified"])
            edited = trainer.revise_training(winner, read_form(
                f'(revise-training "{winner.id}" (template-edit [6 (get coords 0) 0] [6 1 0]))'), {})
            self.assertEqual(edited.parent, winner.id)
            with self.assertRaisesRegex(ValueError, "listed training challenger"):
                trainer.revise_training(winner, read_form('(revise-training "unlisted" (template-edit 0 1))'), {})
            with self.assertRaisesRegex(ValueError, "Training edit 2"):
                trainer.revise_training(winner, read_form(
                    '(revise-training "incumbent" (template-edit [view memory] [v m]) (template-edit absent 0))'), {})
            self.assertEqual(db.execute("SELECT COUNT(*) FROM revisions").fetchone()[0], 4)

    def test_region_measurements_clip_flatten_and_preserve_bounded_results(self):
        grid = [[1, 2, 3], [4, 5, 6], [7, 2, 9]]
        for x, y, w, h in ((-1, -1, 3, 3), (2, 1, 4, 4), (-4, -3, 2, 2),
                           (1, 0, 0, 2), (1, 0, 2, 0), (0, 0, 3, 3)):
            expected = [v for j, row in enumerate(grid) for i, v in enumerate(row)
                        if x <= i < x + w and y <= j < y + h]
            self.assertEqual(region(grid, x, y, w, h), expected)
        with self.assertRaises(ValueError):
            region(grid, True, 0, 1, 1)
        with self.assertRaises(ValueError):
            region(grid, 0, 0, -1, 1)
        form = read_prog('(defprog summary [grids] (map (fn [g] (count-of (region g 0 0 3 3) 2)) grids))')
        measured = analyze_samples(training_analyzer(form, 1), [grid] * 900)
        self.assertEqual(measured["result"], [2] * 900)
        with self.assertRaisesRegex(ValueError, "JSON bytes"):
            analyze_samples(lambda _: "x" * 13000, [])
        with self.assertRaisesRegex(ValueError, "plain-data"):
            analyze_samples(lambda _: object(), [])

    def test_grid_edges_connect_passable_cells_without_wrapping_or_padding(self):
        build = training_analyzer(read_prog("(defprog graph [args] (grid-edges (get args 0) (get args 1)))"), 1)
        self.assertEqual(build([3, [1, 0, 1, 1, 1]]), [[3], [], [], [0, 4], [3]])
        self.assertEqual(build([2, [1, 1, 1, 1]]), [[2, 1], [3, 0], [0, 3], [1, 2]])
        self.assertEqual(build([1, [1, 1, 0, 1]]), [[1], [0], [], []])
        self.assertEqual(build([5, []]), [])
        for args in ([0, []], [True, [1]], [2, "xx"], [64, [1] * 4097]):
            with self.assertRaisesRegex(ValueError, "grid-edges"):
                build(args)

    def test_directed_distances_follow_edges_to_any_supplied_goal(self):
        graph = [[1, 2], [0, 3], [2], [], [1], []]
        self.assertEqual(distances_to(graph, [3, 5, 3]), [2, 1, -1, 0, 2, 0])
        self.assertEqual(distances_to(graph, []), [-1] * 6)
        self.assertEqual(distances_to([], []), [])
        for neighbors, goals in (([[False]], [0]), ([[1]], []), ([[]], [-1]), ([0], []),
                                 ([[]] * 4097, []), ([[0] * 32769], [])):
            with self.assertRaises(ValueError):
                distances_to(neighbors, goals)

    def test_in_region_retains_coordinates_and_complete_changes(self):
        run = training_analyzer(read_prog("(defprog select [args] (in-region (get args 0) -1 1 3 2))"), 1)
        records = [[1, 2, 3, 9], [0, 0], [2, 1], [-1, 1], [0, 3], [1, 2, 3, 9]]
        self.assertEqual(run([records]), [records[0], records[3], records[5]])
        self.assertEqual(run([[]]), [])
        for invalid in ([[1]], [[0, 2, 3]], [[True, 0]], [[0, 1]] * 4097):
            with self.subTest(invalid=invalid[:1]), self.assertRaises(ValueError):
                run([invalid])

    def test_only_training_replay_envelopes_allow_an_implicit_final_parenthesis(self):
        query = '(inspect-training "incumbent" "seen" 0 [0] (defprog inspect [ss] (len ss)))'
        note = '(with-training-note "topic" "text" ' + query + ')'
        probe = '(probe-training "incumbent" "seen" 0 0 [[[1]]])'
        for full in (query, note, probe):
            self.assertEqual(read_training_action(full), (read_form(full), full))
            text = full[:-1] + " ; outer close omitted"
            with self.assertRaises(ValueError):
                read_form(text)
            form, recorded = read_training_action(text)
            self.assertEqual(form, read_form(full))
            self.assertEqual(read_form(recorded), form)
        for text in (query[:-2], query.replace("[0]", "[0)"), "(finish-round",
                     '(with-training-note "a" "b" (finish-round)', "(template-edit 1 2",
                     '(test-palette "incumbent" "seen" 0 [] 1 0', '(defprog arc-policy [v m] [[1] m]',
                     '(finish-round) ' + query[:-1], '(inspect-training "unterminated'):
            with self.subTest(source=text), self.assertRaises(ValueError):
                read_training_action(text)

    def test_frame_scans_preserve_row_order_and_pairwise_comparison(self):
        grid = [[0, 1, 0], [], (1, 0), "10"]
        self.assertEqual(points(grid, 1), [[1, 0], [0, 2]])
        self.assertEqual(points(grid, "1"), [[0, 3]])
        marker = float("nan")
        before = [[1, 2, 3], [marker], (4, 5), []]
        after = [[1, 2], [marker], (6, 5), [7]]
        self.assertEqual(pixel_changes(before, after), [[0, 1, marker, marker], [0, 2, 4, 6]])

    def test_bounds_accepts_checked_pixel_changes(self):
        form = read_prog('(defprog delta [grids] (bounds (pixel-changes (get grids 0) (get grids 1))))')
        measure = training_analyzer(form, 1)
        base = [[1, 2, 3], [4, 5, 6]]
        self.assertEqual(measure([base, base]), [])
        self.assertEqual(measure([base, [[1, 9, 3], [4, 5, 8]]]), [1, 0, 2, 1])

    def test_challenger_source_changes_reconstruct_across_branches(self):
        padding = " ".join(f"(+ {i} x)" for i in range(36))
        with TemporaryDirectory() as folder, closing(open_store(Path(folder) / STORE)) as db:
            trainer = Trainer(db, Player(worlds, 4), [], [], None)
            root = trainer.space.commit(f'(defprog f [x] (do "zero" {padding} 5))')
            incumbent = trainer.space.commit(f'(defprog f [x] (do "zero" {padding} 9))', root)
            sibling = trainer.space.commit(f'(defprog f [x] (do "one" {padding} 5))', root)
            delta = challenger_feedback(incumbent, sibling, "", None)["changes_from_incumbent"]
            self.assertEqual(len(delta), 2)
            form = incumbent.form
            for change in delta:
                form = replace_subtree(form, change["path"], read_form(change["before"]), read_form(change["after"]))
            self.assertEqual(form, sibling.form)

    def test_training_challenger_details_can_be_requested_without_an_sdk_replay(self):
        calls = count()
        with TemporaryDirectory() as folder, closing(open_store(Path(folder) / STORE)) as db:
            trainer = Trainer(db, Player(worlds, 4), [("seen", 0)], [("seen", 1)], None)
            incumbent = trainer.bootstrap()
            challenger = trainer.space.commit(ADAPTIVE, incumbent)
            trainer.evaluate(challenger, trainer.training, "training")

            def propose(inc, evidence, history, previous):
                row, = challenger_context(history, previous)
                match next(calls):
                    case 0:
                        self.assertNotIn("details_on_request", row)
                        return f'(inspect-training "{inc.id}" "seen" 0 0)'
                    case 1:
                        self.assertTrue(row["details_on_request"])
                        self.assertEqual(row["trials"][0]["quality"], history[0]["trials"][0]["quality"])
                        return f'(inspect-training "{challenger.id}")'
                    case 2:
                        self.assertEqual(row, history[0])
                        self.assertEqual(row["revision"], challenger.id)
                        return "(finish-round)"
                    case 3:
                        return '(inspect-training "unlisted")'
                    case _:
                        self.assertIn("listed training challenger", previous["error"])
                        return "(finish-round)"

            trainer.propose = propose
            result = trainer.run(2)
            self.assertEqual(result["active_revision"], incumbent.id)
            self.assertEqual(result["rounds"][0]["inspection_sdk"]["resets"], 1)
            self.assertFalse(result["rounds"][1]["inspection_sdk"])

    def test_inspection_followups_keep_every_games_progress_and_focus_frame_detail(self):
        with TemporaryDirectory() as folder, closing(open_store(Path(folder) / STORE)) as db:
            trainer = Trainer(db, Player(worlds, 4), [("first", 0), ("second", 0)], [], None)
            good = trainer.space.commit(ADAPTIVE)
            trials = trainer.evaluate(good, trainer.training, "training")
            trials[0]["workers"] = [{"role": "one", "usage": {"input_tokens": 300, "output_tokens": 20}},
                                    {"role": "two", "usage": {}, "paired_reply": True}]
            full = training_evidence(trials)
            focused = training_evidence(trials, ["second", 0])
            self.assertEqual(focused[1], full[1])
            self.assertNotIn("observations", focused[0])
            self.assertEqual(focused[0]["reported_worker_tokens"], {"input_tokens": 300, "output_tokens": 20})
            for key in ("task", "quality", "progress_steps", "worker_count", "recent_moves"):
                self.assertEqual(focused[0][key], full[0][key])

    def test_prompt_row_patterns_round_trip_across_snapshots(self):
        row = "0011" * 16
        other = "a" * 64
        initial = {"grid_rows": [[0, 1, row], [2, 3, other]], "levels": 0}
        final = {"grid_rows": [[0, 2, other], [3, 3, row]], "levels": 1}
        original = {"initial": initial, "early_actions": [{"move": [1]}], "final": final}
        encoded = training_observations(original)
        patterns = encoded["row_patterns"]
        for key in ("initial", "final"):
            frame = encoded[key]
            restored = [[a, b, patterns[i]] for a, b, i in frame["grid_rows"]]
            self.assertEqual(frame | {"grid_rows": restored}, original[key])
        self.assertEqual(encoded["early_actions"], original["early_actions"])
        self.assertEqual(training_observations({"initial": initial}), {"initial": initial})

    def test_requested_frames_share_rows_without_rewriting_measured_data(self):
        rows = ["f0" * 32, "2a" * 32]
        views = [{"view": {"levels": i, "grid_rows": [[0, 1, rows[i]], [2, 3, rows[1 - i]]]}} for i in range(2)]
        measured = {"analysis": "arbitrary", "result": {"grid_rows": [[0, 1, "unchanged"]], "row_patterns": [2]}}
        samples = [*views, measured]
        encoded = json.loads(render_inspections(samples))
        self.assertEqual(encoded["observations"][-1], measured)
        for src, out in zip(views, encoded["observations"]):
            spans = out["view"]["grid_rows"]
            out["view"]["grid_rows"] = [[lo, hi, encoded["row_patterns"][row]] for lo, hi, row in spans]
            self.assertEqual(out, src)
        self.assertEqual(json.loads(render_inspections([views[0], measured])), [views[0], measured])

    def test_fuel_profile_preserves_live_checked_fuel_through_recursive_and_shadowed_lets(self):
        from arc_selfplay import capabilities
        from prog_eval import compile_prog, fuel_left

        caps = capabilities() | {"fuel-left": fuel_left}
        runner = compile_prog(read_prog("""(defprog walk [n]
          (let [value (if (> n 1) (let [value 5] value) 2)
                nested (if (> n 0) (walk (- n 1)) (fuel-left))]
            nested))"""), caps)
        measure = compile_prog(read_prog("""(defprog measure [worker]
          (let [before (fuel-left) result (worker 4) after (fuel-left)] [before result after]))"""), caps)
        measured, counts = profile_outer_bindings(runner)
        before, result, after = measure(runner)
        self.assertEqual(measure(measured), [before, result, after])
        self.assertEqual(set(counts), {"value", "nested", "(body)"})
        self.assertGreater(counts["nested"], counts["value"])
        self.assertIn(before - after - sum(counts.values()), range(1, 12))
        previous = counts.copy()
        self.assertEqual(measure(measured), [before, result, after])
        self.assertEqual(counts, previous + previous)

    def test_parallel_training_profiles_match_uninstrumented_games_and_reach_the_trainer(self):
        with closing(open_store(":memory:")) as db:
            player = Player(worlds, 4, game_jobs=2)
            tasks = [("first", 0), ("second", 1)]
            trainer = Trainer(db, player, tasks, [], None)
            policy = trainer.space.commit(ADAPTIVE)
            recorded = trainer.evaluate(policy, tasks, "training")
            for normal, measured, evidence in zip(player.trials(policy, tasks), recorded, training_evidence(recorded)):
                costs = dict(evidence["fuel"]["bindings_to_progress"])
                self.assertGreater(costs["marks"], costs["row"])
                self.assertLessEqual(sum(costs.values()), normal["instructions_to_progress"])
                self.assertEqual(measured["fuel"].pop("bindings_to_progress"), list(map(list, costs.items())))
                self.assertEqual(measured, normal)

    def test_live_worker_receives_lossless_grid_role_task_and_evidence(self):
        budget = ArcModelBudget(100_000, 10_000)
        reply = {"source": "(defprog arc-worker [view memory] 1)",
                 "usage": {"input_tokens": 500, "output_tokens": 10}}
        evidence = {"row_patterns": ["keep verbatim"], "notes": [["with spaces", 1]]}
        rows = ["0" * 64, "f" * 64]
        with patch("subscription.subscription_client") as client:
            provider = client.return_value
            provider.return_value = reply
            worker = live_worker(budget)
            for sequence, shared in ((rows, False), (rows * 4, True)):
                with self.subTest(shared=shared):
                    spans = [[i, i, row] for i, row in enumerate(sequence)]
                    view = {"levels": 1, "grid_rows": spans}
                    self.assertEqual(worker(view, "mapper", "find exit", evidence), reply)
                    prompt = provider.call_args.args[1]
                    payload = json.loads(prompt.rsplit("\n\n", 1)[1])
                    self.assertEqual("row_patterns" in payload, shared)
                    if shared:
                        patterns = payload.pop("row_patterns")
                        encoded = payload["view"]["grid_rows"]
                        payload["view"]["grid_rows"] = [[a, b, patterns[i]] for a, b, i in encoded]
                    self.assertEqual(payload, {"role": "mapper", "task": "find exit",
                                               "view": view, "evidence": evidence})
            client.assert_called_once_with(prompt_limit=None)

    def test_delimiter_diagnostics_identify_the_mismatch_and_its_opener(self):
        source = '(defprog invalid [view memory]\n  (let [answer [1 2)] answer))'
        with self.assertRaisesRegex(ValueError, r"Mismatched delimiters at line 2, column 20.*line 2, column 16"):
            read_prog(source)

    def test_parallel_games_keep_order_pairing_and_nested_worker_concurrency(self):
        marker = ContextVar("test_marker", default="")
        marker.set("trial context")
        workers = Barrier(4, timeout=5)

        def work(view, role, objective, evidence):
            self.assertEqual(marker.get(), "trial context")
            workers.wait()
            return {"source": "(defprog arc-worker [view memory] 1)"}

        source = """(defprog arc-policy [view memory]
          (let [team (delegate [["a" "one" []] ["b" "two" []]])
                target (get (points (get view "grid") 9) 0)]
            [[6 (get target 0) 0] memory]))"""
        tasks = [("first", 0), ("second", 1)]
        with TemporaryDirectory() as folder, closing(open_store(Path(folder) / STORE)) as db:
            player = Player(worlds, 3, work, 2, game_jobs=2)
            trainer = Trainer(db, player, tasks, [], None)
            policy = trainer.space.commit(source)
            cache = {}
            first = trainer.evaluate(policy, tasks, "training", cache)
            second = trainer.evaluate(policy, tasks, "training", cache)
            for results in (first, second):
                self.assertEqual([tuple(row["task"]) for row in results], tasks)
                self.assertTrue(all(row["verified"] and row["state"] == "WIN" for row in results))
                self.assertTrue(all("source" in w and "error" not in w for row in results for w in row["workers"]))
            self.assertTrue(all(w["paired_reply"] for row in second for w in row["workers"]))
            self.assertEqual([r["trace"] for r in first], [r["trace"] for r in second])
            repeated = list(player.trials(policy, [tasks[0], tasks[0]], cache))
            self.assertTrue(all(w["paired_reply"] for row in repeated for w in row["workers"]))

    def test_concurrent_workers_wait_for_reservations_and_recheck_actual_costs(self):
        for charge, admitted in ((100, True), (2600, False)):
            with self.subTest(charge=charge):
                budget = ArcModelBudget(100_000, 6000)
                entered, waiting, release = Event(), Event(), Event()
                def provider(policy, prompt):
                    if prompt == "first":
                        entered.set()
                        if not release.wait(4):
                            raise AssertionError("First worker was never released")
                    return {"source": "ok", "usage": {"input_tokens": 500, "output_tokens": charge}}
                def call(label):
                    return budget.call(provider, label, "worker", "worker", wait_for_inflight=True)
                condition_wait = budget.lock.wait
                def observed_wait():
                    waiting.set()
                    return condition_wait(timeout=3)
                with patch.object(budget.lock, "wait", observed_wait), ThreadPoolExecutor(2) as pool:
                    first = pool.submit(call, "first")
                    self.assertTrue(entered.wait(3))
                    second = pool.submit(call, "second")
                    try:
                        self.assertTrue(waiting.wait(3))
                    finally:
                        release.set()
                    self.assertEqual(first.result()["source"], "ok")
                    if admitted:
                        self.assertEqual(second.result()["source"], "ok")
                    else:
                        with self.assertRaises(InsufficientTokens):
                            second.result()
                self.assertEqual(budget.usage_by_actor()["worker"]["calls"], 2 if admitted else 1)
                self.assertEqual(budget.report()["output"]["tokens-reserved"], 0)

    def test_training_and_workers_share_the_model_allowance(self):
        budget = ArcModelBudget(50_000, 6000)
        calls = []

        def invoke(policy, prompt):
            calls.append(prompt)
            return {"source": ADAPTIVE, "usage": {"input_tokens": 14000, "output_tokens": 2000}}

        budget.call(invoke, "draft a harness", "arc-trainer", "arc-policy")
        with self.assertRaisesRegex(InsufficientTokens, "ARC output token allowance"):
            budget.call(invoke, "choose an action", "arc-worker", "arc-worker")
        self.assertEqual(calls, ["draft a harness"])
        report = budget.report()
        self.assertEqual(report["input"]["tokens-charged"], 14000)
        self.assertEqual(report["output"]["tokens-charged"], 2000)
        self.assertTrue(all(entry["tokens-reserved"] == 0 for entry in report.values()))
        self.assertEqual(budget.usage_by_actor(),
                         {"arc-trainer": {"calls": 1, "input_tokens": 14000, "output_tokens": 2000}})

    def test_partial_worker_usage_and_cache_coverage_are_reported_per_actor(self):
        budget = ArcModelBudget(100_000, 16_000)
        trainer = {"usage": {"input_tokens": 18000, "input_tokens_details": {"cached_tokens": 13000}, "output_tokens": 700}}
        worker = {"error": "No source", "usage": {"output_tokens": 310}}
        budget.call(lambda *_: trainer, "propose", "arc-trainer", "arc-policy")
        budget.call(lambda *_: worker, "move", "arc-worker", "arc-worker")
        usage = budget.usage_by_actor()
        actual, partial = usage["arc-trainer"], usage["arc-worker"]
        self.assertEqual((actual["cached_input_tokens"], actual["calls_with_cache_usage"]), (13000, 1))
        self.assertEqual((partial["calls"], partial["failed_calls"], partial["output_tokens"]), (1, 1, 310))
        self.assertNotIn("input_tokens", partial)
        charged = budget.report()["input"]["tokens-charged"]
        self.assertEqual(actual["input_tokens"] + partial["estimated_input_tokens"], charged)
        budget.begin_round()
        self.assertEqual(budget.usage_by_actor(), {})
        self.assertEqual(partial["failed_calls"], 1)

    def test_input_reservations_learn_from_measured_provider_usage(self):
        budget = ArcModelBudget(116_348, 100_000)
        prompt = "x" * 131_034
        calls = []

        def invoke(policy, prompt):
            calls.append(prompt)
            return {"source": ADAPTIVE, "usage": {"input_tokens": 59_202, "output_tokens": 2527}}

        budget.call(invoke, prompt, "arc-trainer", "arc-policy")
        with self.assertRaisesRegex(InsufficientTokens, "ARC input token allowance"):
            budget.call(invoke, prompt, "arc-trainer", "arc-policy")
        self.assertEqual(len(calls), 1)
        self.assertEqual(budget.report()["input"]["tokens-left"], 57_146)

    def test_training_rounds_restart_both_allowances_after_budget_exhaustion(self):
        budget = ArcModelBudget(55_000, 6000)
        sources = iter(["(defprog arc-policy [view memory] (unknown))", ADAPTIVE])

        def invoke(policy, prompt):
            return {"source": next(sources), "usage": {"input_tokens": 26000, "output_tokens": 2500}}

        def propose(incumbent, evidence, history, previous):
            return budget.call(invoke, "Draft the harness", "arc-trainer", "arc-policy")["source"]

        with TemporaryDirectory() as folder, closing(open_store(Path(folder) / STORE)) as db:
            trainer = Trainer(db, Player(worlds, 4), [("seen", 0)], [("seen", 1)], propose)
            result = trainer.run(2, budget)

        first, second = result["rounds"]
        self.assertIn("ARC output token allowance cannot reserve", first["stopped"])
        self.assertIsNone(second["stopped"])
        self.assertEqual(first["active_revision"], second["initial_revision"])
        self.assertNotEqual(result["active_revision"], result["initial_revision"])
        for report in (first, second):
            self.assertEqual(report["model_budget"]["input"]["tokens-charged"], 26000)
            self.assertEqual(report["model_budget"]["output"]["tokens-charged"], 2500)
            self.assertEqual(report["model_usage"]["arc-trainer"]["calls"], 1)
            self.assertGreater(report["elapsed_seconds"], 0)
            self.assertGreaterEqual(report["evolution_effects"]["propose"], 1)
            self.assertEqual(report["policy_effects"]["step"], report["trial_sdk_calls"]["live_steps"])

    def test_proposal_timeout_consumes_an_attempt_and_retries_in_the_same_round(self):
        budget = ArcModelBudget(100_000, 12_000)
        attempts = []
        diagnostic = "Codex subscription request timed out after 180s."

        def invoke(policy, prompt):
            if len(attempts) == 1:
                raise SubscriptionTimeout(diagnostic)
            return {"source": ADAPTIVE, "usage": {"input_tokens": 26000, "output_tokens": 2500}}

        def propose(incumbent, evidence, history, previous):
            attempts.append(previous)
            return budget.call(invoke, "Draft the harness", "arc-trainer", "arc-policy")["source"]

        with TemporaryDirectory() as folder, closing(open_store(Path(folder) / STORE)) as db:
            trainer = Trainer(db, Player(worlds, 4), [("seen", 0)], [("seen", 1)], propose)
            result = trainer.run(1, budget)
            first = db.execute("SELECT source,error FROM arc_proposals ORDER BY id LIMIT 1").fetchone()

        self.assertEqual(first, (None, diagnostic))
        self.assertEqual(attempts, [None, {"revision": None, "source": None, "error": diagnostic, "finished": False}])
        self.assertNotEqual(result["active_revision"], result["initial_revision"])
        self.assertEqual(result["rounds"][0]["model_budget"]["output"]["tokens-charged"],
                         REQUEST_OUTPUT_RESERVATION + 2500)

    def test_template_edit_uses_a_unique_incumbent_subtree_and_passes_the_same_gates(self):
        sources = iter([
            '(template-edit (get view (? key)) None)',
            """
            (template-edit [move (? updated-memory)]
              (let [mark (get (points (get view "grid") 9) 0)]
                [[6 (get mark 0) (get mark 1)] (? updated-memory)]))
            """,
        ])
        feedback = []

        def propose(incumbent, evidence, history, previous):
            if previous:
                feedback.append(previous["error"])
            return next(sources)

        with TemporaryDirectory() as folder, closing(open_store(Path(folder) / STORE)) as db:
            trainer = Trainer(db, Player(worlds, 4), [("seen", 0)], [("seen", 1)], propose)
            result = trainer.run(1)
            active = trainer.space.load(result["active_revision"])
            stages = db.execute("SELECT stage FROM arc_trials WHERE revision=?", (active.id,)).fetchall()

        self.assertEqual(len(feedback), 1)
        self.assertIn("Ambiguous template edit", feedback[0])
        self.assertEqual(active.parent, result["initial_revision"])
        self.assertIn('(put memory "turn" (+ turn 1))', active.source)
        self.assertEqual(stages, [("training",), ("confirmation",)])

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
                if previous and previous["revision"] is not None:
                    trials = {trial["stage"]: trial for trial in history[0]["trials"]}
                    self.assertEqual(trials["training"]["trace_difference"], {
                        "action_number": 1, "incumbent_moves": [[6, 7, 0]], "challenger_moves": [[6, 1, 0]],
                    })
                    self.assertNotIn("trace_difference", trials["confirmation"])
                feedback.append(previous["error"] if previous else None)
                return next(proposals)

            with closing(open_store(state / STORE)) as db:
                trainer = Trainer(db, player, training, confirmation, propose)
                improved = trainer.run(1)
                self.assertNotEqual(improved["active_revision"], improved["initial_revision"])
                self.assertEqual(improved["lineage"], [improved["active_revision"], improved["initial_revision"]])
                receipts = [json.loads(row[0]) for row in db.execute("SELECT receipt FROM arc_trials")]
                self.assertTrue(all(row["verified"] and row["task"][0] == "seen" for row in receipts))
                self.assertEqual(sent, [[["seen", 0]]] * 3)
                self.assertEqual(feedback, [None, "Unbound name: unknown",
                                            "Fresh confirmation did not reproduce a verified improvement."])

            contents = (state / STORE).read_bytes()
            comparison = evaluate_saved(
                state, player, [improved["initial_revision"], improved["active_revision"]], [2]
            )
            old, new = (row["trials"] for row in comparison["revisions"])
            held_out = {row["task"][0] for row in new}
            self.assertEqual(held_out, {"dc22", "tr87"})
            self.assertTrue(held_out.isdisjoint(TRAIN))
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

    def test_articoder_can_inspect_recorded_training_actions_only(self):
        budget = ArcModelBudget(120_000, 40_000)
        rejected = None
        attempts = count()

        def propose(incumbent, evidence, history, previous):
            nonlocal rejected
            match next(attempts):
                case 0:
                    source = OVERFIT
                case 1:
                    rejected = previous["revision"].id
                    source = f'(inspect-training "{rejected}" "seen" 1 0)'
                case 2:
                    self.assertIn("No matching training episode", previous["error"])
                    source = f'(inspect-training "{rejected}" "seen" 0 2)'
                case 3:
                    self.assertIn("Action number must be between 0 and 1", previous["error"])
                    source = f'(inspect-training "{rejected}" "seen" 0 1)'
                case 4:
                    observation = previous["inspections"][0]
                    self.assertEqual(observation["revision"], rejected)
                    self.assertEqual(observation["task"], ["seen", 0])
                    self.assertEqual(observation["action_number"], 1)
                    self.assertEqual(observation["move"], [6, 1, 0])
                    self.assertEqual(observation["view"]["state"], "WIN")
                    self.assertEqual(observation["view"]["levels"], 1)
                    source = f'(inspect-training "{rejected}" "seen" 0 [1 0])'
                case 5:
                    self.assertEqual([entry["action_number"] for entry in previous["inspections"]], [1, 0])
                    self.assertEqual(previous["inspections"][-1]["view"]["state"], "NOT_FINISHED")
                    source = f'(inspect-training "{rejected}" "seen" 1 0)'
                case 6:
                    self.assertIn("No matching training episode", previous["error"])
                    self.assertEqual([entry["action_number"] for entry in previous["inspections"]], [1, 0])
                    source = (f'(inspect-training "{rejected}" "seen" 0 [0 1] '
                              '(defprog scores [samples] (map (fn [s] [(get s "move") '
                              '(get (get s "view") "levels") (len (get (get s "view") "grid"))]) samples)))')
                case 7:
                    record = previous["inspections"][-1]
                    self.assertEqual(record["analysis"], "scores")
                    self.assertEqual(record["result"], [[None, 0, 1], [[6, 1, 0], 1, 1]])
                    self.assertEqual(record["action_numbers"], [0, 1])
                    source = f'(inspect-training "{rejected}" "seen" 0 0 (defprog bad [samples] (get samples 9)))'
                case 8:
                    self.assertIn("Training analysis failed", previous["error"])
                    self.assertEqual(previous["inspections"][-1]["analysis"], "scores")
                    self.assertEqual(previous["inspection_task"], ["seen", 0])
                    source = ADAPTIVE
                case _:
                    self.fail("Unexpected extra proposal")
            return budget.call(
                lambda policy, prompt: {"source": source, "usage": {"input_tokens": 12_000, "output_tokens": 2000}},
                "Train", "arc-trainer", "arc-policy",
            )["source"]

        with TemporaryDirectory() as folder, closing(open_store(Path(folder) / STORE)) as db:
            trainer = Trainer(db, Player(worlds, 4), [("seen", 0)], [("seen", 1)], propose)
            result = trainer.run(1, budget)
            self.assertEqual(trainer.space.load(result["active_revision"]).form, read_prog(ADAPTIVE))
        self.assertEqual(next(attempts), 9)
        self.assertEqual(result["trials"], 8)

    def test_verified_level_gain_can_justify_a_worker_tradeoff(self):
        better = program("arc-better")
        first = {"task": ["first", 0], "verified": True, "quality": [0, 1, -15, -194, -3]}
        second = {"task": ["second", 0], "verified": True, "quality": [0, 1, -4, -90, -3]}
        incumbent = [first, second]
        more_workers = first | {"quality": [0, 1, -15, -194, -4]}
        more_levels = second | {"quality": [0, 3, -25, -395, -4]}
        self.assertTrue(better([more_workers, more_levels], incumbent))
        self.assertFalse(better([more_workers, second], incumbent))
        self.assertFalse(better([more_workers, more_levels | {"verified": False}], incumbent))
        self.assertFalse(better([first | {"quality": [0, 0, 0, 0, 0]}, more_levels], incumbent))

    def test_rollouts_choose_from_successor_views_with_private_branch_memory(self):
        class CounterWorld:
            def __init__(self, task):
                self.game_id = task[0]
            def view(self):
                return observation("NOT_FINISHED", 0, 1, [1, 2], [[[self.position]]])
            def reset(self):
                self.position = 0
                return self.view()
            def step(self, move):
                self.position += move[0]
                return self.view()

        driver = """(rollout 3 (defprog walk [v m]
          (let [n (lookup m "steps" 0) x (get (get (get v "grid") 0) 0)]
            (if (= n 2) None [[(if (= (% x 3) 0) 2 1)] (put m "steps" (+ n 1))]))))"""
        request = '(probe-training "incumbent" "seen" 0 0 '
        with closing(open_store(":memory:")) as db:
            player = Player(CounterWorld, 6, probe_limit=6)
            trainer = Trainer(db, player, [("seen", 0)], [], None)
            policy = trainer.space.commit('(defprog arc-policy [v m] [[1] m])')
            trial = player.trial(policy, ("seen", 0))
            recorded = {("incumbent", ("seen", 0)): trial}
            usage = Counter()
            result, = trainer.inspect_training(read_form(request + f'[{driver} {driver}])'), recorded, usage)
            self.assertEqual([(r["branch"], r["move"]) for r in result["result"]],
                             [(0, [2]), (0, [1]), (1, [2]), (1, [1])])
            self.assertEqual(usage, {"resets": 2, "branch_steps": 4})
            fixed, = trainer.inspect_training(read_form(request + '[[[2] [1]] [[2] [1]]])'), recorded)
            self.assertEqual(result, fixed)
            single = trainer.inspect_training(read_form(request + driver + ')'), recorded)
            self.assertEqual(single, trainer.inspect_training(read_form(request + f'[{driver}])'), recorded))
            for form, error in (('[(rollout 7 (defprog f [v m] None))]', "at most"),
                                ('[(rollout 1 (defprog f [v] None))]', "public view"),
                                ('[(rollout 1 (defprog f [v m] (delegate [])))]', "Unbound name"),
                                ('[(rollout 1 (defprog f [v m] [[7] m]))]', "not available"),
                                ('[(rollout 1 (defprog spin [v m] (spin v m)))]', "fuel exhausted")):
                with self.subTest(form=form), self.assertRaisesRegex(ValueError, error):
                    trainer.inspect_training(read_form(request + form + ')'), recorded)

    def test_checked_probe_program_compares_siblings_then_extends_its_choice(self):
        class Fork:
            def __init__(self, task):
                self.game_id = task[0]
                self.value = 0
            def reset(self):
                return observation("NOT_FINISHED", 0, 1, [1, 2], [[[self.value]]])
            def step(self, move):
                self.value = self.value * 10 + move[0]
                return self.reset()

        form = '''(probe-training "incumbent" "seen" 0 0
          (defprog explore [root]
            (let [pixel (fn [p] (get (get (get (get p "view") "grid") 0) 0))
                  siblings (map-checked (fn [m] (try-move 0 m)) [[1] [2]])
                  a (get siblings 0) b (get siblings 1)
                  best (if (< (pixel a) (pixel b)) a b)
                  next (try-move (get best "node") [1])]
              [(pixel a) (pixel b) (pixel next)])))'''
        with closing(open_store(":memory:")) as db:
            calls = count()
            def propose(incumbent, evidence, history, previous):
                if next(calls) == 0:
                    return form
                receipt = previous["inspections"][-1]
                self.assertEqual(receipt["result"], [1, 2, 11])
                self.assertEqual([(p["from"][1], p["action_number"]) for p in receipt["continuations"]],
                                 [(2, 1), (3, 2)])
                return "(finish-round)"
            trainer = Trainer(db, Player(Fork, 4, probe_limit=3), [("seen", 0)], [], propose)
            report = trainer.run(1)
            self.assertEqual(report["rounds"][0]["inspection_sdk"], {"resets": 3, "replay_steps": 1, "branch_steps": 3})
            trial = json.loads(db.execute("SELECT receipt FROM arc_trials WHERE stage='training'").fetchone()[0])
            records = {("incumbent", ("seen", 0)): trial}
            for source, message in ((form.replace("[1] [2]", "[1] [2] [1]"), "at most 3 moves"),
                                    (form.replace("(get best \"node\")", "99"), "node already returned")):
                with self.assertRaisesRegex(ValueError, message):
                    trainer.inspect_training(read_form(source), records)
            first, = db.execute("SELECT MIN(proposal) FROM arc_training_branches").fetchone()
            continued = form.replace('"seen" 0 0', f'"seen" 0 [{first} 3]')
            result = trainer.inspect_training(read_form(continued), records)[0]
            self.assertEqual(result["result"], [111, 112, 1111])

    def test_training_branch_continuations_replay_their_exact_public_path(self):
        class Corridor:
            altered = False
            def __init__(self, task):
                self.game_id = task[0]
                self.position = 0
            def view(self):
                return observation("NOT_FINISHED", 0, 1, [1, 2], [[
                    [self.position, int(self.altered and self.position == 2)]]])
            def reset(self):
                self.position = 0
                return self.view()
            def step(self, move):
                self.position += move[0]
                return self.view()

        path = '(probe-training "incumbent" "seen" 0 '
        measure = '(defprog read-pos [samples] (map (fn [s] (get (get (get (get s "view") "grid") 0) 0)) samples))'
        calls = count()
        handle = None
        with TemporaryDirectory() as folder, closing(open_store(Path(folder) / STORE)) as db:
            player = Player(Corridor, 5, probe_limit=2)
            def propose(incumbent, evidence, history, previous):
                nonlocal handle
                match next(calls):
                    case 0:
                        return '(with-training-note "corridor" "Two moves reach the corner." ' + path + '0 [[[1] [1]]] ' + measure + '))'
                    case 1:
                        sample = previous["inspections"][-1]
                        self.assertEqual(sample["result"], [0, 1, 2])
                        handle = sample["continuations"][0]["from"]
                        note = previous["training_notes"][0]
                        self.assertEqual((note["source_proposal"], note["saved_result_bytes"]), (handle[0], 7))
                        recovered = trainer.recall_experiment(handle[0], [("seen", 0)],
                                                              read_form("(defprog last [result] (get result 2))"))
                        self.assertEqual(recovered["result"], 2)
                        self.assertEqual(previous["training_notes"][0]["positions"],
                                         {"task": ["seen", 0], "proposal": handle[0], "branches": [[0, 2]]})
                        return path + f'[{handle[0]} {handle[1]}] [[[2] [1]]] ' + measure + ')'
                    case _:
                        sample = previous["inspections"][-1]
                        self.assertEqual((sample["probe_from"], sample["result"]), (2, [2, 4, 5]))
                        return "(finish-round)"
            trainer = Trainer(db, player, [("seen", 0)], [], propose)
            report = trainer.run(1)
            self.assertEqual(report["rounds"][0]["inspection_sdk"],
                             {"resets": 2, "replay_steps": 2, "branch_steps": 4})
            self.assertEqual(report["active_revision"], report["initial_revision"])
            trial = json.loads(db.execute("SELECT receipt FROM arc_trials WHERE stage='training'").fetchone()[0])
            restarted = Trainer(db, player, [("seen", 0)], [], None)
            recorded = {("incumbent", ("seen", 0)): trial}
            form = read_form(path + f'[{handle[0]} 0] [[[2]]] ' + measure + ')')
            self.assertEqual(restarted.inspect_training(form, recorded)[0]["result"], [2, 4])
            for field, value in (("revision", "other"), ("initial", "other"), ("game_id", "other")):
                with self.assertRaisesRegex(ValueError, "No matching training continuation"):
                    restarted.inspect_training(form, {("incumbent", ("seen", 0)): trial | {field: value}})
            end, = db.execute("SELECT MAX(proposal) FROM arc_training_branches").fetchone()
            with self.assertRaisesRegex(ValueError, "episode move limit"):
                restarted.inspect_training(read_form(path + f'[{end} 0] [[[1] [1]]])'), recorded)
            parent = restarted.space.active(ROUTE, "arc-policy")
            child = restarted.space.commit('(defprog arc-policy [view memory] [[2] memory])', parent)
            restarted.space.authorize(ROUTE, child.program, restarted.suite, lambda _: True)
            restarted.space.activate(ROUTE, child, parent.id)
            current, = restarted.evaluate(child, [("seen", 0)], "training")
            current_records = {("incumbent", ("seen", 0)): current}
            catalog = read_form('(inspect-training "incumbent" "seen" 0 "positions")')
            groups = restarted.inspect_training(catalog, current_records)[0]["positions"]
            self.assertIn({"proposal": handle[0], "topic": "corridor", "note": "Two moves reach the corner.",
                           "branches": [[0, 2]]}, groups)
            resumed, = restarted.inspect_training(form, current_records)
            self.assertEqual((resumed["position_source_revision"], resumed["result"]), (parent.id, [2, 4]))
            Corridor.altered = True
            with self.assertRaisesRegex(ValueError, "could not be reproduced"):
                restarted.inspect_training(form, current_records)

    def test_training_probes_branch_from_verified_frames_and_account_for_sdk_work(self):
        class TwoMoves(World):
            def reset(self):
                self.moves = 0
                return super().reset()

            def step(self, move):
                self.moves += 1
                return super().reset() if self.moves == 1 else super().step(move)

        prefix = '(probe-training "incumbent" "seen" 0 1 '
        paths = '[[[6 1 0] [6 0 0]] [[6 0 0]]]'
        measure = '(defprog states [samples] (map (fn [s] [(get s "branch") (get s "step") (get (get s "view") "state")]) samples))'
        calls = count()

        def propose(incumbent, rows, history, previous):
            match next(calls):
                case 0:
                    # The outer diagnostic parenthesis can be omitted on the wire.
                    return prefix + paths + ' ' + measure
                case 1:
                    result = previous["inspections"][-1]
                    self.assertEqual(result["probe_from"], 1)
                    self.assertEqual(result["result"], [[None, 0, "NOT_FINISHED"], [0, 1, "WIN"], [1, 1, "GAME_OVER"]])
                    return '(probe-training "incumbent" "held" 2 0 [[[6 1 0]]])'
                case 2:
                    self.assertIn("No matching training episode", previous["error"])
                    return "(finish-round)"
            self.fail("Unexpected proposal")

        with TemporaryDirectory() as folder, closing(open_store(Path(folder) / STORE)) as db:
            player = Player(lambda task: TwoMoves(*task), 4, probe_limit=3)
            trainer = Trainer(db, player, [("seen", 0)], [("seen", 1)], propose)
            report = trainer.run(1)
            self.assertEqual(report["initial_revision"], report["active_revision"])
            self.assertEqual(report["rounds"][0]["inspection_sdk"], {"resets": 2, "replay_steps": 2, "branch_steps": 2})
            self.assertEqual(db.execute("SELECT resets,replay_steps,branch_steps FROM arc_training_inspections").fetchall(),
                             [(2, 2, 2)])
            trial = json.loads(db.execute("SELECT receipt FROM arc_trials WHERE stage='training'").fetchone()[0])
            recordings = {("incumbent", ("seen", 0)): trial}
            raw, = trainer.inspect_training(read_form(prefix + paths + ')'), recordings)
            self.assertEqual([item["levels"] for item in raw["result"]], [1, 0])
            with self.assertRaisesRegex(ValueError, "at most 3 moves"):
                trainer.inspect_training(read_form(prefix + '[[[6 0 0] [6 0 0] [6 0 0] [6 0 0]]])'), recordings)
            trial["trace"][0]["frame"] = "unreproducible"
            with self.assertRaisesRegex(ValueError, "could not be reproduced"):
                trainer.inspect_training(read_form(prefix + paths + ')'), recordings)

    def test_restarted_trainer_can_recover_its_failed_public_experiment_source(self):
        source = '(probe-training "incumbent" "seen" 0 0 [[[3]]])'
        tasks = [("seen", 0)]
        with TemporaryDirectory() as folder:
            path = Path(folder) / STORE
            first = iter([source, "(finish-round)"])
            with closing(open_store(path)) as db:
                Trainer(db, Player(worlds, 4), tasks, [], lambda *_: next(first)).run(1)
                number, error = db.execute("SELECT id,error FROM arc_proposals WHERE source=?", (source,)).fetchone()
                self.assertTrue(error)
                db.execute("INSERT INTO arc_proposals(incumbent,source,error) VALUES (?,?,?)",
                           ("old", source.replace('"seen"', '"elsewhere"'), "unrelated"))
                db.commit()
            calls = count()
            def propose(incumbent, evidence, history, previous):
                if next(calls) == 0:
                    self.assertEqual(training_evidence(evidence)[0]["earlier_experiment_error"],
                                     {"proposal": number, "error": error})
                    return f"(inspect-training {number})"
                item = previous["inspections"][-1]
                self.assertEqual((item["source_proposal"], item["source"], item["error"]), (number, source, error))
                return "(finish-round)"
            with closing(open_store(path)) as db:
                trainer = Trainer(db, Player(worlds, 4), tasks, [], propose)
                self.assertEqual(trainer.run(1)["rounds"][0]["inspection_sdk"], {})
                for other in (number + 1, number + 2):
                    with self.assertRaisesRegex(ValueError, "current practice task"):
                        trainer.recall_experiment(other, tasks)

    def test_oversized_probe_result_can_be_queried_after_restart_without_sdk_replay(self):
        class OpenWorld(World):
            def step(self, move):
                return self.reset()

        tasks = [("seen", 0)]
        player = Player(lambda task: OpenWorld(*task), 3, probe_limit=2)
        source = ('(probe-training "incumbent" "seen" 0 0 [[[6 0 0]]] '
                  '(defprog measure [samples] (map (fn [i] "abcdefghijklmnop") (range 800))))')
        summary = '(defprog summary [result] [(len result) (get result 799)])'
        with TemporaryDirectory() as folder:
            path = Path(folder) / STORE
            with closing(open_store(path)) as db:
                collected = []
                def propose(incumbent, evidence, history, previous):
                    if not previous:
                        return source
                    collected.append(previous["inspections"][-1])
                    return "(finish-round)"
                Trainer(db, player, tasks, [], propose).run(1)
                item, = collected
                number = item["source_proposal"]
                self.assertEqual(item["continuations"], [{"from": [number, 0], "action_number": 1}])
                self.assertEqual(item["saved_result_bytes"], 15201)
            with closing(open_store(path)) as db:
                replies = []
                def recall(incumbent, evidence, history, previous):
                    if not replies:
                        replies.append(number)
                        return f"(inspect-training {number} {summary})"
                    self.assertEqual(previous["inspections"][-1]["result"], [800, "abcdefghijklmnop"])
                    return "(finish-round)"
                trainer = Trainer(db, player, tasks, [], recall)
                self.assertEqual(trainer.run(1)["rounds"][0]["inspection_sdk"], {})
                self.assertEqual(trainer.recall_experiment(number, tasks)["saved_result_bytes"], 15201)
                with self.assertRaisesRegex(ValueError, "current practice task"):
                    trainer.recall_experiment(number, [("other", 0)], read_form(summary))
                with self.assertRaisesRegex(ValueError, "JSON bytes"):
                    trainer.recall_experiment(number, tasks, read_form("(defprog identity [result] result)"))
                adaptive = ('(probe-training "incumbent" "seen" 0 0 (defprog experiment [root] '
                            '(do (try-move 0 [6 0 0]) (map (fn [i] "abcdefghijklmnop") (range 800)))))')
                drafts = iter([adaptive, "(finish-round)"])
                trainer.propose = lambda *args: next(drafts)
                trainer.run(1)
                stored = db.execute("SELECT proposal,branch FROM arc_training_branches ORDER BY proposal DESC LIMIT 1").fetchone()
                self.assertGreater(stored[0], number)
                self.assertEqual(stored[1], 1)

    def test_notes_retain_unmeasured_probe_outcomes_and_selected_frames(self):
        tasks = [("seen", 0)]
        player = Player(worlds, 3, probe_limit=2)
        actions = iter([
            '(with-training-note "branches" "Compare clicks." (probe-training "incumbent" "seen" 0 0 [[[6 0 0]] [[6 1 0]]]))',
            '(with-training-note "frames" "Compare views." (inspect-training "incumbent" "seen" 0 [0 1]))',
            '(finish-round)',
        ])
        with closing(open_store(":memory:")) as db:
            trainer = Trainer(db, player, tasks, [], lambda *_: next(actions))
            trainer.run(1)
            handles = dict(db.execute("SELECT topic,proposal FROM arc_training_notes"))
            restored = Trainer(db, player, tasks, [], None)
            probes = restored.recall_experiment(handles["branches"], tasks, read_form(
                '(defprog summarize [rows] (map (fn [r] [(get r "branch") (get r "levels")]) rows))'))
            self.assertEqual(probes["result"], [[0, 0], [1, 1]])
            frames = restored.recall_experiment(handles["frames"], tasks, read_form(
                '(defprog summarize [rows] (map (fn [r] (get r "action_number")) rows))'))
            self.assertEqual(frames["result"], [0, 1])
            self.assertFalse(restored.inspection_sdk)

    def test_training_notes_survive_restarts_and_keep_the_latest_finding_per_topic(self):
        seen = []
        outputs = iter([
            '(with-training-note "motion" "Compare two moves." (finish-round))',
            '(with-training-note "motion" "Checked both moves."\r\n   (finish-round))',
            '(finish-round)',
        ])

        def propose(incumbent, rows, history, previous):
            seen.append(previous["training_notes"] if previous else [])
            return next(outputs)

        with TemporaryDirectory() as folder:
            for _ in range(3):
                with closing(open_store(Path(folder) / STORE)) as db:
                    trainer = Trainer(db, Player(worlds, 4), [("seen", 0)], [("seen", 1)], propose)
                    revision = trainer.run(1)["active_revision"]
                    self.assertEqual(db.execute("SELECT source FROM arc_proposals ORDER BY id DESC LIMIT 1")
                                     .fetchone()[0], "(finish-round)")
        self.assertEqual(seen, [[], [{"topic": "motion", "note": "Compare two moves.", "incumbent": revision}],
                                [{"topic": "motion", "note": "Checked both moves.", "incumbent": revision}]])

    def test_cheaper_checked_decisions_can_promote_on_identical_wins(self):
        slow = '''(defprog arc-policy [view memory]
          (let [ps (points (get view "grid") 9)
                xs (map (fn [p] (get p 0)) ps) ys (map (fn [p] (get p 1)) ps)
                b [(min xs) (min ys) (max xs) (max ys)]]
            [[6 (get b 0) (get b 1)] memory]))'''
        fast = '''(defprog arc-policy [view memory]
          (let [b (bounds (points (get view "grid") 9))]
            [[6 (get b 0) (get b 1)] memory]))'''
        with TemporaryDirectory() as folder, closing(open_store(Path(folder) / STORE)) as db:
            trainer = Trainer(db, Player(worlds, 4), [("seen", 0)], [("seen", 1)], lambda *args: fast)
            root = trainer.bootstrap()
            base = trainer.space.commit(slow, root)
            trainer.space.authorize(ROUTE, base.program, "fixture", lambda revision: True)
            trainer.space.activate(ROUTE, base, root.id)
            active = trainer.run(1)["active_revision"]
            self.assertEqual(trainer.space.load(active).form, read_prog(fast))
            receipts = [json.loads(data) for data, in db.execute(
                "SELECT receipt FROM arc_trials WHERE stage='confirmation' ORDER BY id"
            )]
            old, new = receipts
            self.assertEqual(new["quality"], old["quality"])
            self.assertEqual(new["trace"][0]["frame"], old["trace"][0]["frame"])
            self.assertLess(new["instructions_to_progress"], old["instructions_to_progress"])
            del old["instructions_to_progress"]
            self.assertFalse(trainer.better([new], [old]))

    def test_training_pairs_equal_worker_requests_and_confirmation_draws_fresh_replies(self):
        calls = count(1)

        def work(view, role, objective, evidence):
            return {"source": f"(defprog arc-worker [view memory] {next(calls)})"}

        jobs = '[["visual" "identify the target" 0] ["visual" "identify the target" 0]]'
        extra_job = '["visual" "identify the target" 1]'
        source = f'(defprog arc-policy [view memory] (let [workers (delegate {jobs})] [[6 3 0] memory]))'
        candidate = source.replace(jobs, jobs[:-1] + " " + extra_job + "]").replace("[6 3 0]", "[6 1 0]")
        # Using the same scenario for both stages makes a cache leak observable.
        suite = [("seen", 0)]
        with TemporaryDirectory() as folder, closing(open_store(Path(folder) / STORE)) as db:
            trainer = Trainer(db, Player(worlds, 4, work, 3), suite, suite, lambda *args: candidate)
            seed = trainer.bootstrap()
            base = trainer.space.commit(source, seed)
            trainer.space.authorize(ROUTE, base.program, "test-incumbent", lambda revision: True)
            trainer.space.activate(ROUTE, base, seed.id)
            result = trainer.run(1)
            receipts = [
                json.loads(row[0])["workers"]
                for row in db.execute("SELECT receipt FROM arc_trials WHERE stage != 'bootstrap' ORDER BY id")
            ]

        self.assertNotEqual(result["active_revision"], base.id)
        self.assertEqual(next(calls), 7)
        for baseline, challenger in (receipts[:2], receipts[2:]):
            sources = [worker["source"] for worker in baseline]
            self.assertEqual(len(set(sources)), 2)
            self.assertEqual([worker["source"] for worker in challenger[:2]], sources)
            self.assertEqual([worker.get("paired_reply", False) for worker in challenger], [True, True, False])
            a, b, c = challenger
            self.assertEqual((a["request_sha256"], a["request_index"]), (b["request_sha256"], 0))
            self.assertEqual(b["request_index"], 1)
            self.assertNotEqual(a["request_sha256"], c["request_sha256"])
            self.assertEqual(c["request_index"], 0)
        self.assertTrue({worker["source"] for worker in receipts[0]}.isdisjoint(
            worker["source"] for worker in receipts[2]
        ))

    def test_resuming_with_more_workers_preserves_policy_lineage_and_receipts(self):
        delegated = ADAPTIVE.replace("(let [row", '(let [ignored (delegate [["target" "Find it" []]]) row')

        def work(view, role, objective, evidence):
            return {"source": "(defprog arc-worker [view memory] None)"}

        with TemporaryDirectory() as folder, closing(open_store(Path(folder) / STORE)) as db:
            training = [("seen", 0)]
            confirmation = [("seen", 1)]
            before = Trainer(db, Player(worlds, 4, work, 4), training, confirmation, lambda *args: delegated)
            original = before.run(1)
            receipts = db.execute("SELECT receipt FROM arc_trials ORDER BY id").fetchall()
            self.assertTrue(all(json.loads(row[0])["worker_limit"] == 4 for row in receipts))

            after = Trainer(db, Player(worlds, 4, work, 32), training, confirmation, lambda *args: ADAPTIVE)
            result = after.run(1)
            all_receipts = db.execute("SELECT receipt FROM arc_trials ORDER BY id").fetchall()
            self.assertEqual(all_receipts[:len(receipts)], receipts)
            self.assertTrue(all(json.loads(row[0])["worker_limit"] == 32 for row in all_receipts[len(receipts):]))
            self.assertEqual(result["lineage"][1:], original["lineage"])
            self.assertNotEqual(after.suite, before.suite)
            self.assertEqual(result["worker_limit"], 32)
            with self.assertRaisesRegex(ValueError, "Training scenarios or play allowances differ"):
                Trainer(db, Player(worlds, 5, work, 32), training, confirmation, None)

    def test_confirmation_failure_returns_the_full_candidate_source_to_articoder(self):
        failing = f'''(defprog arc-policy [view memory]
                       (let [padding "{"x" * 2600}"
                             row (get (get view "grid") 0)]
                         (if (= (get row 2) 9) (put [] 0 7) [[6 1 0] memory])))'''

        def propose(incumbent, evidence, history, previous):
            if not history:
                return failing
            latest = history[0]
            self.assertIn("(put [] 0 7)", latest["source"])
            trial = latest["trials"][0]
            self.assertEqual(trial["stage"], "confirmation")
            self.assertEqual(trial["error"], "put requires a memory map and a string key")
            return ADAPTIVE

        with TemporaryDirectory() as folder, closing(open_store(Path(folder) / STORE)) as db:
            trainer = Trainer(db, Player(worlds, 4), [("seen", 0)], [("seen", 1)], propose)
            result = trainer.run(1)
            self.assertNotEqual(result["active_revision"], result["initial_revision"])

    def test_rejected_template_edit_is_reported_against_its_incumbent(self):
        edit = '\n(template-edit [move (? updated-memory)] None)'

        def propose(incumbent, evidence, history, previous):
            if not history:
                return edit
            latest = history[0]
            self.assertEqual(latest["revision"], previous["revision"].id)
            self.assertEqual(latest["template_edit_against_incumbent"], edit)
            self.assertNotIn("source", latest)
            return "(finish-round)"

        with TemporaryDirectory() as folder, closing(open_store(Path(folder) / STORE)) as db:
            trainer = Trainer(db, Player(worlds, 4), [("seen", 0)], [("seen", 1)], propose)
            result = trainer.run(1)
            self.assertEqual(result["active_revision"], result["initial_revision"])

    def test_policy_can_read_remaining_fuel_and_stop_with_verified_progress(self):
        class TwoLevels(World):
            def reset(self):
                return observation("NOT_FINISHED", 0, 2, [6], [self.grid])

            def step(self, move):
                return observation("NOT_FINISHED", 1, 2, [6], [self.grid])

        source = '''(defprog arc-policy [view memory]
                      (if (= (get view "levels") 0)
                        [[6 1 0] (put memory "initial-fuel" (fuel-left))]
                        (if (< (fuel-left) (get memory "initial-fuel")) None [[6 1 0] memory])))'''
        with TemporaryDirectory() as folder, closing(open_store(Path(folder) / STORE)) as db:
            player = Player(lambda task: TwoLevels(*task), 4, fuel=1024)
            trainer = Trainer(db, player, [("seen", 0)], [("seen", 1)], None)
            policy = trainer.space.commit(source)
            trial = player.trial(policy, ("seen", 0))
            self.assertEqual((trial["levels"], trial["steps"], trial["state"]), (1, 1, "NOT_FINISHED"))
            self.assertTrue(trial["verified"], trial["error"])
            measured = trial["trace"][0]["fuel"]
            self.assertGreater(measured, 0)
            self.assertEqual(trial["fuel"], {
                "limit": 1024, "remaining_after_last_move": 1024 - measured,
                "peak_decision": {"move_number": 1, "instructions": measured},
            })

    def test_shape_guards_and_nonmap_lookup_keep_training_alive(self):
        bad = '(defprog arc-policy [view memory] (lookup "unexpected" "move" None))'
        guarded = '''(defprog arc-policy [view memory]
                       (let [payload "unexpected" marker (get (points (get view "grid") 9) 0)
                             moves [[6 (get marker 0) (get marker 1)]]]
                         (if (map? payload)
                           (lookup payload "move" None)
                           (if (vector? moves) [(get moves 0) memory] None))))'''
        with TemporaryDirectory() as folder, closing(open_store(Path(folder) / STORE)) as db:
            sources = iter([bad, guarded])
            trainer = Trainer(db, Player(worlds, 4), [("seen", 0)], [("seen", 1)], lambda *args: next(sources))
            result = trainer.run(1)
            bad_receipt = db.execute("SELECT receipt FROM arc_trials WHERE json_extract(receipt, '$.error') IS NOT NULL").fetchone()
            self.assertEqual(json.loads(bad_receipt[0])["error"], "lookup requires a map")
            self.assertNotEqual(result["active_revision"], result["initial_revision"])

    def test_repeated_rejected_revision_is_only_replayed_once_per_round(self):
        attempts = []

        def propose(incumbent, evidence, history, previous):
            attempts.append(previous["error"] if previous else None)
            return "(defprog arc-policy [view memory] None)"

        with TemporaryDirectory() as folder, closing(open_store(Path(folder) / STORE)) as db:
            suite = [(str(game), 0) for game in range(5)]
            trainer = Trainer(db, Player(worlds, 4), suite, suite, propose)
            result = trainer.run(2)

        self.assertEqual(len(attempts), 6)
        for offset in (0, 3):
            self.assertIsNone(attempts[offset])
            self.assertEqual(attempts[offset + 1], "The training trial did not show a verified improvement.")
            self.assertIn("already failed the verified training comparison this round", attempts[offset + 2])
        self.assertEqual(result["active_revision"], result["initial_revision"])
        self.assertEqual(result["trials"], 25)

    def test_worker_dispatch_failure_allows_repeating_the_same_proposal(self):
        source = """(defprog arc-policy [view memory]
          (let [workers (delegate [["target" "Choose the click" []]])]
            (if (get workers 0) [[6 1 0] memory] None)))"""
        calls = count()

        def work(view, role, objective, evidence):
            if next(calls) == 0:
                return {"error": "Worker unavailable."}
            return {"source": "(defprog arc-worker [view memory] None)"}

        with TemporaryDirectory() as folder, closing(open_store(Path(folder) / STORE)) as db:
            tasks = [("seen", 0)]
            trainer = Trainer(db, Player(worlds, 4, work, 1), tasks, tasks, lambda *args: source)
            result = trainer.run(1)
        self.assertNotEqual(result["active_revision"], result["initial_revision"])
        self.assertEqual(next(calls), 3)

    def test_metered_training_can_use_more_attempts_and_finish_voluntarily(self):
        budget = ArcModelBudget(300_000, 40_000)
        invalid = "(defprog arc-policy [view memory] (unknown))"
        rejected = [f"(defprog arc-policy [view memory] (do {attempt} None))" for attempt in range(8)]
        sources = iter([invalid, *rejected, "(finish-round)"])
        suite = [(str(game), 0) for game in range(5)]

        def invoke(policy, prompt):
            return {"source": next(sources), "usage": {"input_tokens": 12_000, "output_tokens": 3000}}

        def propose(incumbent, evidence, history, previous):
            return budget.call(invoke, "Draft the harness", "arc-trainer", "arc-policy")["source"]

        with TemporaryDirectory() as folder, closing(open_store(Path(folder) / STORE)) as db:
            trainer = Trainer(db, Player(worlds, 4), suite, suite, propose)
            result = trainer.run(1, budget)
            records = db.execute("SELECT source,error FROM arc_proposals ORDER BY id").fetchall()

        self.assertEqual(result["active_revision"], result["initial_revision"])
        self.assertIsNone(result["stopped"])
        self.assertEqual(records, [(invalid, "Unbound name: unknown")] +
                         [(source, None) for source in rejected] + [("(finish-round)", None)])
        self.assertEqual(result["trials"], 50)
        self.assertEqual(budget.report()["input"]["tokens-charged"], 120_000)

    def test_worker_return_samples_are_small_detached_plain_data(self):
        result = [[6, 3, 1], {"n": 7}]
        snapshot = worker_result(result)
        result[1]["n"] = 9
        self.assertEqual(snapshot, {"value": [[6, 3, 1], {"n": 7}]})
        self.assertEqual(worker_result([0] * 4096), {"type": "vector", "length": 4096})
        self.assertEqual(worker_result(lambda: None), {"type": "callable"})
        self.assertEqual(worker_result(None), {"value": None})

    def test_policy_recovers_from_a_worker_error_and_keeps_shared_fuel_and_probes(self):
        bad_worker = '''(defprog arc-worker [view memory]
                          (do (probe [[6 1 0]])
                              (map (fn [x] (+ x 1)) (range 80))
                              (get memory "last_move")))'''
        policy_source = '''(defprog arc-policy [view memory]
                            (let [workers (delegate [["main" "Test a move" []] ["backup" "Find a move" []]])
                                  before (fuel-left)
                                  choice (try-worker (get workers 0) view memory)]
                              (if (= choice None)
                                (if (> (- before (fuel-left)) 300)
                                  (try-worker (get workers 1) view memory)
                                  None)
                                choice)))'''

        def work(view, role, objective, evidence):
            return {"source": bad_worker if role == "main" else ADAPTIVE.replace("arc-policy", "arc-worker")}

        with TemporaryDirectory() as folder, closing(open_store(Path(folder) / STORE)) as db:
            player = Player(worlds, 4, work, 2, 1, fuel=4096)
            trainer = Trainer(db, player, [("seen", 0)], [("seen", 1)], None)
            policy = trainer.space.commit(policy_source)
            trial = player.trial(policy, ("seen", 0))
            self.assertTrue(trial["verified"], trial["error"])
            self.assertEqual((trial["levels"], trial["steps"], trial["probe_steps"]), (1, 1, 1))
            self.assertEqual(trial["workers"][0]["error"], "'last_move'")
            self.assertNotIn("error", trial["workers"][1])
            bad, good = [w["try_worker"] for w in trial["workers"]]
            self.assertEqual((bad["calls"], bad["errors"], bad["last"]["error"]), (1, 1, "'last_move'"))
            self.assertGreater(bad["instructions"], 300)
            self.assertEqual((good["calls"], good["errors"]), (1, 0))
            self.assertEqual(good["last"], {"step": 0, "returned": {"value": [[6, 1, 0], {}]}})
            details = training_evidence([trial])[0]["workers"]
            self.assertEqual(details[1]["following_live_move"], [6, 1, 0])
            self.assertEqual(details[1]["hired_after_moves"], 0)

            exhausted = Player(worlds, 4, work, 2, 1, fuel=256).trial(policy, ("seen", 0))
            self.assertEqual(exhausted["error"], "Program evaluation fuel exhausted.")
            self.assertEqual((exhausted["steps"], exhausted["probe_steps"]), (0, 1))
            self.assertEqual(exhausted["workers"][0]["try_worker"]["errors"], 1)
            self.assertIn("fuel exhausted", exhausted["workers"][0]["try_worker"]["last"]["error"])

    def test_policy_delegates_work_reuses_a_skill_and_probes_before_acting(self):
        assignments = []
        sessions = []
        long_task = "Produce an alternative " + "detail " * 215

        def work(view, role, objective, evidence):
            assignments.append((view, role, objective, evidence))
            source = '''(defprog arc-worker [view memory]
                           (let [row (get (get view "grid") 0)
                                 in-row (fn [x] (< x (len row)))
                                 marked (fn [x] (= (get row x) 9))
                                 xs (range (len row))]
                             (if (all in-row xs)
                               (if (any marked xs) [[6 (get (filter marked xs) 0) 0] memory] None)
                               None)))'''
            if role == "marker":
                source = '''(defprog arc-worker [view memory]
                              (let [parts (delegate [["pixel" "Locate the exact pixel" []]])]
                                ((get parts 0) view memory)))'''
            return {"source": source, "usage": {"output_tokens": 25}}

        def tracked_world(task):
            world = worlds(task)
            sessions.append(world)
            return world

        with TemporaryDirectory() as folder:
            player = Player(tracked_world, 4, work, 3, 1)
            with closing(open_store(Path(folder) / STORE)) as db:
                trainer = Trainer(db, player, [("seen", 0)], [("seen", 1)], None)
                baseline = trainer.run(0)
                parent = trainer.space.load(baseline["active_revision"])
                policy = trainer.space.commit(
                    f'''(defprog arc-policy [view memory]
                         (let [parts (delegate [["marker" "Read the marker" []]
                                                ["backup" {json.dumps(long_task)} []]])
                               saved (remember-skill "marker" (get parts 0))
                               worker (skill "marker")
                               decisions (map-checked (fn [program] (program view memory)) [worker])
                               decision (get decisions 0)
                               trials (map-checked (fn [move] (probe [move])) [(get decision 0)])
                               trial (get trials 0)]
                           (if (= (get (get trial 0) "state") "WIN")
                               decision
                               ((get parts 1) view memory))))''', parent,
                )
                sessions.clear()
                receipt = player.trial(policy, ("unseen", 2))
                self.assertEqual(receipt["state"], "WIN")
                self.assertTrue(receipt["verified"])
                self.assertEqual(receipt["steps"], 1)
                self.assertEqual(receipt["probe_steps"], 1)
                self.assertEqual(receipt["probe_sdk_calls"], 1)
                self.assertEqual(receipt["sdk_calls"],
                                 {"live_resets": 1, "live_steps": 1, "probe_resets": 1, "probe_replay_steps": 0,
                                  "probe_steps": 1, "verification_resets": 1, "verification_steps": 1})
                self.assertEqual(len(sessions), 3)
                self.assertEqual(receipt["policy_effects"], {"delegate": 2, "remember-skill": 1,
                                                           "skill": 1, "probe": 1, "step": 1})
                self.assertCountEqual([assignment[1:] for assignment in assignments], [
                    ("marker", "Read the marker", []), ("backup", long_task, []),
                    ("pixel", "Locate the exact pixel", []),
                ])
                self.assertTrue(all("game_id" not in assignment[0] for assignment in assignments))
                self.assertEqual([worker["role"] for worker in receipt["workers"]], ["marker", "backup", "pixel"])
                self.assertTrue(all(worker["usage"] == {"output_tokens": 25} for worker in receipt["workers"]))
