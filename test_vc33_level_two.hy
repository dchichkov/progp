(import unittest)
(import arc_practice)
(import arcengine [GameAction])
(import test_arc_practice_acceptance [open-game assert-frame replay-step])

(setv GAME "vc33" LIMIT 1000)

(defn fresh-trace [case limit]
  (setv [env arcade] (open-game GAME))
  (.assertIsNotNone case env)
  (.assertTrue case (callable (getattr arc_practice "explore" None)))
  (setv report (arc_practice.explore env GameAction limit))
  (.assertIsInstance case report dict)
  (.assertEqual case (.get report "game_id") "vc33-5430563c")
  report)

(defn replay-trace [case report limit]
  (setv events (.get report "events"))
  (.assertIsInstance case events list)
  (.assertTrue case events)
  (setv [env arcade] (open-game GAME))
  (.assertIsNotNone case env)
  (setv frame None steps 0 best-before-loss 0 lost False)
  (for [[index event] (enumerate events)]
    (.assertIsInstance case event dict)
    (setv kind (.get event "kind"))
    (when (= index 0) (.assertEqual case kind "reset"))
    (if (= kind "reset")
        (do
          (setv frame (.reset env))
          (assert-frame case frame GAME)
          (.assertEqual case frame.levels_completed 0))
        (do
          (.assertEqual case kind "step")
          (.assertEqual case frame.state.name "NOT_FINISHED")
          (+= steps 1)
          (.assertLessEqual case steps limit)
          (setv frame (replay-step case env frame (.get event "action_id") (.get event "data")))
          (assert-frame case frame GAME)
          (when (= frame.state.name "GAME_OVER") (setv lost True))
          (when (not lost) (setv best-before-loss (max best-before-loss frame.levels_completed))))))
  (.assertEqual case (.get report "step_count") steps)
  (.assertEqual case (.get report "levels_completed") frame.levels_completed)
  (.assertEqual case (.get report "state") frame.state.name)
  #(steps best-before-loss))

(defclass FixturePreflight [unittest.TestCase]
  (defn test_offline_vc33_trace_and_replay_contract [self]
    (setv report (fresh-trace self 1))
    (setv [steps best] (replay-trace self report 1))
    (.assertEqual self steps 1)))

(defclass VC33LevelTwo [unittest.TestCase]
  (defn test_fresh_trace_clears_two_levels_before_game_over [self]
    (setv report (fresh-trace self LIMIT))
    (setv [steps best] (replay-trace self report LIMIT))
    (.assertGreaterEqual self best 2 f"Independent vc33 replay reached only {best} completed levels before any GAME_OVER ({steps} SDK steps).")))
