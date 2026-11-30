(import hy json sqlite3 unittest project_agent)
(import contextlib [closing])
(import pathlib [Path])
(import unittest.mock [patch])
(import agent_forms [source-of])
(import board_actions [board-action])
(import project_fixture [check-fixture])
(import repo_files [snapshot])
(import test_project_planner_signals [claim seed-post])
(import test_project_public_planning [backend])
(import test_project_topic_reply [fixture render strings])

(defn counts [post up down]
  (hy.as-model `(tally ~post :up ~up :down ~down :score ~(- up down) :pledges 0 :volunteers [])))

(defn board-rows [path]
  (with [db (closing (sqlite3.connect (+ (.as-uri (.resolve (Path path))) "?mode=ro") :uri True))]
    (.execute db "BEGIN")
    (lfor [name] (.execute db "SELECT name FROM sqlite_master WHERE type='table' AND name NOT LIKE 'sqlite_%' ORDER BY name")
      [name (sorted (.execute db f"SELECT * FROM [{name}]") :key repr)])))

(defn exercise [case replay]
  (with [values (fixture)]
    (setv [folder root base path _ _ actor] values
          post (seed-post values)
          plus `(signal! ~post "+1") tally `(tally ~post)
          later "planner-replay-witness/later-vote"
          stop "planner replay witness reached acceptance"
          interrupted "planner replay witness interrupted"
          replies [(source-of plus) (RuntimeError interrupted)]
          acceptance-prompts [] result {} real-ask project_agent.ask)
    (defn invoke [policy prompt]
      (setv request (.join "\n" (strings [policy prompt])))
      (when (in "Return (milestone" request)
        (.assertTrue case replies "Unexpected extra planning request")
        (setv reply (.pop replies 0))
        (when (isinstance reply RuntimeError) (raise reply))
        (return {"fixture" True "source" reply}))
      (when (in "Return (acceptance" request)
        (.append acceptance-prompts request)
        (raise (RuntimeError stop)))
      (.fail case "Unexpected model request"))
    (defn resume [run stage #* args #** options]
      (when (or (!= stage "plan") (.get result "resumed"))
        (return (real-ask run stage #* args #** options)))
      (try
        (setv report (get run :report) initial (len (.get report "requests" [])))
        (with [_ (.assertRaisesRegex case RuntimeError (+ "^" interrupted "$"))]
          (real-ask run stage #* args #** options))
        (.assertEqual case replies [])
        (.assertEqual case (board-action root backend actor.address tally None) (counts post 1 0))
        (setv receipts (.get report "board_actions" []))
        (.assertEqual case (len receipts) 1)
        (.assertEqual case (get receipts 0 "action") (source-of plus))
        (.assertEqual case (hy.read (get receipts 0 "tally")) (counts post 1 0))
        (.assertNotEqual case (get receipts 0 "event") later)
        (setv checkpoint (/ folder "paused-report.json"))
        (.write-text checkpoint (json.dumps report :default str) :encoding "utf-8")
        (.assertEqual case (board-action root backend actor.address `(signal! ~post "-1") later) (counts post 0 1))
        (setv before (board-rows path)
              restored (json.loads (.read-text checkpoint :encoding "utf-8"))
              rebuilt (dict run) (get rebuilt :report) restored)
        (.assertGreater case (len (get restored "requests")) initial)
        (when replay (.append replies (source-of plus)))
        (.append replies (render `(milestone ~claim ["topic_fixture_value.hy"] "Verify the pinned fixture value")))
        (setv form (real-ask rebuilt stage #* args #** options)
              (get result "resumed") True
              (get result "tally") (board-action root backend actor.address tally None)
              (get result "boards") [before (board-rows path)]
              (get result "receipts") [receipts (.get restored "board_actions")])
        form
        (except [error Exception]
          (setv (get result "error") error)
          (raise))))
    ;; Forward both calls to the real planner; keep its host context alive across the interruption.
    (with [_ (patch "project_agent.check_project" :side-effect check-fixture)
           _ (patch "project_agent.ask" :new resume)]
      (try
        (project_agent.experiment root base ["README.md"] "Choose a milestone for the pinned value"
                                  invoke (/ folder "planner-replay") :actor actor :backend backend)
        (except [error Exception]
          (unless (or (in "error" result) (and (isinstance error RuntimeError) (= (str error) stop)))
            (.fail case (+ "Planning did not reach acceptance: " (str error)))))))
    (.assertNotIn case "error" result (str (.get result "error")))
    (.assertTrue case (.get result "resumed") "The interrupted planner did not resume")
    (.assertEqual case replies [])
    (.assertEqual case (len acceptance-prompts) 1)
    (.assertIn case claim (get acceptance-prompts 0))
    (.assertEqual case (get result "tally") (counts post 0 1)
                  "Replaying the interrupted +1 must not overwrite the later -1")
    (.assertEqual case #* (get result "boards") "Reentry must not add a board effect")
    (.assertEqual case #* (get result "receipts") "Reentry must not duplicate the receipt")))

(defclass FixturePreflight [unittest.TestCase]
  (defn test_interrupted_plan_can_resume_without_resending [self]
    (exercise self False)))

(defclass PlannerSignalReplay [unittest.TestCase]
  (defn test_resending_interrupted_vote_preserves_later_vote [self]
    (exercise self True)))

(defclass LostPlannerReceipt [unittest.TestCase]
  (defn test_committed_slot_recovers_its_action_and_original_tally [self]
    (with [values (fixture)]
      (setv [folder root base _ _ _ actor] values post (seed-post values)
            positive `(signal! ~post "+1") query `(tally ~post)
            out (/ folder "lost-receipt") report-path (/ out "report.json")
            tree (snapshot root base) save project_agent.save-report prompts [])
      (.mkdir out)
      (defn plan [#* forms]
        (setv replies (iter forms)
              report (if (.exists report-path) (json.loads (.read-text report-path))
                       {"status" "running" "base" base "backend" backend "identity" actor.address "requests" []})
              run {:out out :principal actor :snapshot tree :report report
                   :invoke (fn [policy prompt]
                             (.append prompts prompt)
                             {"fixture" True "source" (source-of (next replies))})})
        (project_agent.choose-milestone run {"goal" claim} ["topic_fixture_value.hy"]))
      (defn interrupt-save [directory report]
        (when (.get report "board_actions") (raise (OSError "lost local receipt")))
        (save directory report))
      (with [_ (patch "project_agent.save_report" :side-effect interrupt-save)
             _ (self.assertRaisesRegex OSError "lost local receipt")]
        (plan positive))
      (self.assertFalse (.get (json.loads (.read-text report-path)) "board_actions"))
      (self.assertEqual (board-action root backend actor.address `(signal! ~post "-1") "later")
                        (counts post 0 1))
      (setv alias (/ folder "reopened-job"))
      (.symlink-to alias out :target-is-directory True)
      (setv out alias)
      (with [(self.assertRaisesRegex ValueError "slot")] (plan query))
      (plan positive `(milestone ~claim ["topic_fixture_value.hy"] "Continue"))
      (setv [recovered] (get (json.loads (.read-text report-path)) "board_actions"))
      (self.assertEqual (hy.read (get recovered "tally")) (counts post 1 0))
      (self.assertEqual (board-action root backend actor.address query None) (counts post 0 1))
      (.clear prompts)
      (plan query `(milestone ~claim ["topic_fixture_value.hy"] "Continue"))
      (self.assertIn "3 board actions remain" (get prompts 0))
      (self.assertIn (source-of (counts post 1 0)) (get prompts 0))
      (setv [original current] (get (json.loads (.read-text report-path)) "board_actions"))
      (self.assertEqual original recovered)
      (self.assertEqual (hy.read (get current "tally")) (counts post 0 1))
      (self.assertNotEqual (get current "event") (get original "event")))))
