(import json unittest)
(import agent_forms [source-of])
(import board_actions [board-action planner-board-turn])
(import test_planner_signal_replay [board-rows counts])
(import test_project_planner_signals [seed-post])
(import test_project_public_planning [backend])
(import test_project_topic_reply [fixture])

(defn exercise [case same-turn]
  (with [values (fixture)]
    (setv [folder root _ path _ _ actor] values
          post (seed-post values) address actor.address
          positive `(signal! ~post "+1") query `(tally ~post)
          historical (source-of (counts post 1 0)) current (counts post 0 1)
          checkpoint (/ folder "planner-board-report.json"))
    (defn persist [report]
      (.write-text checkpoint (json.dumps report) :encoding "utf-8"))
    (defn reopen []
      (get (planner-board-turn root backend address
             (json.loads (.read-text checkpoint :encoding "utf-8")) "plan" persist) 1))
    (setv [_ perform] (planner-board-turn root backend address {} "plan" persist))
    (.assertEqual case (.get (perform positive) "tally") historical)
    (.assertEqual case (board-action root backend address `(signal! ~post "-1") "independent-vote") current)
    (setv perform (reopen) observed (perform query))
    (.assertEqual case (.get observed "tally") (source-of current))
    (when (not same-turn) (setv perform (reopen)))
    (setv before (board-rows path) replayed (perform positive)
          live (board-action root backend address query None) after (board-rows path))
    (.assertEqual case (.get replayed "tally") historical "Replay must return the original +1 tally")
    (.assertEqual case live current "Replay must preserve the independent -1 vote")
    (.assertEqual case after before "Replay must not append a signal event or change any board row")
    (.assertEqual case (.get replayed "remaining_actions") (.get observed "remaining_actions"))))

(defclass FixturePreflight [unittest.TestCase]
  (defn test_tally_and_replay_across_turns [self]
    (exercise self False)))

(defclass PlannerTallySignalReplay [unittest.TestCase]
  (defn test_tally_then_replay_in_the_same_resumed_turn [self]
    (exercise self True)))
