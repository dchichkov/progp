(import unittest)
(import test_arc_practice_acceptance [open-game assert-frame replay-step])
(import test_vc33_level_two [GAME LIMIT fresh-trace])

(defn replay-clears [case report limit]
  (setv events (.get report "events"))
  (.assertIsInstance case events list)
  (.assertTrue case events)
  (setv [env arcade] (open-game GAME))
  (.assertIsNotNone case env)
  (setv frame None steps 0 clears [] lost False)
  (for [[index event] (enumerate events)]
    (.assertIsInstance case event dict)
    (setv kind (.get event "kind"))
    (when (= index 0) (.assertEqual case kind "reset"))
    (if (= kind "reset")
        (do
          (setv frame (.reset env))
          (assert-frame case frame GAME)
          (.assertEqual case frame.levels_completed 0)
          (when (and (not lost) (!= clears [1 2 3]))
            (setv clears [])))
        (do
          (.assertEqual case kind "step")
          (.assertEqual case frame.state.name "NOT_FINISHED")
          (+= steps 1)
          (.assertLessEqual case steps limit)
          (setv previous frame.levels_completed)
          (setv frame (replay-step case env frame (.get event "action_id") (.get event "data")))
          (assert-frame case frame GAME)
          (when (= frame.state.name "GAME_OVER") (setv lost True))
          (when (and (not lost) (!= clears [1 2 3]) (!= frame.levels_completed previous))
            (.append clears frame.levels_completed)))))
  (.assertEqual case (.get report "step_count") steps)
  (.assertEqual case (.get report "levels_completed") frame.levels_completed)
  (.assertEqual case (.get report "state") frame.state.name)
  #(steps clears))

(defclass FixturePreflight [unittest.TestCase]
  (defn test_offline_vc33_trace_and_replay_contract [self]
    (setv [steps clears] (replay-clears self (fresh-trace self 1) 1))
    (.assertEqual self steps 1)))

(defclass VC33LevelThree [unittest.TestCase]
  (defn test_fresh_trace_replays_first_three_clears_before_game_over [self]
    (setv [steps clears] (replay-clears self (fresh-trace self LIMIT) LIMIT))
    (.assertEqual self clears [1 2 3]
      f"Independent vc33 replay observed clears {clears} before any GAME_OVER in {steps} SDK steps.")))
