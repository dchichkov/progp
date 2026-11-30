(import unittest)
(import arc_practice)
(import arcengine [GameAction])
(import test_arc_practice_acceptance [open-game assert-frame replay-step])

(setv GAME "ar25" LIMIT 1000)

(defn fresh-trace [case limit]
  (setv [env arcade] (open-game GAME))
  (.assertIsNotNone case env)
  (.assertTrue case (callable (getattr arc_practice "explore" None)))
  (setv report (arc_practice.explore env GameAction limit))
  (.assertIsInstance case report dict)
  (.assertEqual case (.get report "game_id") "ar25-0c556536")
  report)

(defn replay-trace [case report limit]
  (setv events (.get report "events"))
  (.assertIsInstance case events list)
  (.assertTrue case events)
  (setv [env arcade] (open-game GAME))
  (.assertIsNotNone case env)
  (setv frame None steps 0 lost False cleared False)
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
          (setv previous frame.levels_completed)
          (setv frame (replay-step case env frame (.get event "action_id") (.get event "data")))
          (assert-frame case frame GAME)
          (when (= frame.state.name "GAME_OVER") (setv lost True))
          (when (and (not lost) (= previous 0) (= frame.levels_completed 1))
            (setv cleared True)))))
  (.assertEqual case (.get report "step_count") steps)
  (.assertEqual case (.get report "levels_completed") frame.levels_completed)
  (.assertEqual case (.get report "state") frame.state.name)
  #(steps cleared))

(defclass FixturePreflight [unittest.TestCase]
  (defn test_offline_ar25_trace_and_replay_contract [self]
    (setv [steps cleared] (replay-trace self (fresh-trace self 1) 1))
    (.assertEqual self steps 1)))

(defclass AR25LevelOne [unittest.TestCase]
  (defn test_fresh_trace_replays_first_clear_before_game_over [self]
    (setv [steps cleared] (replay-trace self (fresh-trace self LIMIT) LIMIT))
    (.assertTrue self cleared f"Independent ar25 replay never observed a 0-to-1 transition before GAME_OVER in {steps} SDK steps.")))
