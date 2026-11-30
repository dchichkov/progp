(import hy unittest project_agent)
(import contextlib [closing])
(import unittest.mock [patch])
(import agent_forms [source-of])
(import board_actions [board-action signal-forms])
(import identity [principal])
(import mail_store [open-mail])
(import project_fixture [check-fixture])
(import review_board [board board-identity])
(import test_project_public_planning [backend publish-rfc subscription])
(import test_project_topic_reply [fixture git render strings worker])

(setv marker "planner-signal-fixture-rfc" claim "Cover the pinned fixture value"
      stop "planner signal fixture reached acceptance")

(defn seed-post [values]
  (setv path (get values 3))
  (with [db (closing (open-mail path (board-identity backend)))]
    (import mail_store [subscribe!])
    (with [db]
      (subscribe! db worker board subscription)
      (publish-rfc db board marker))
    (hy.models.Integer (get (.fetchone (.execute db "SELECT id FROM messages WHERE destination=? ORDER BY id DESC LIMIT 1" [(source-of board)])) 0))))

(defn tally [post up volunteers]
  (hy.as-model `(tally ~post :up ~up :down 0 :score ~up :pledges ~(len volunteers) :volunteers ~volunteers)))

(defn presentation [text]
  (.join " " (.split (.replace (.replace text (+ (chr 92) "u03bb") "λ") (+ (chr 92) (chr 34)) (chr 34)))))

(defn audit-text [value]
  (cond (isinstance value hy.models.Expression) (source-of value)
        (isinstance value dict) (audit-text (list (.items value)))
        (isinstance value #(tuple list)) (.join "\n" (map audit-text value))
        True (str value)))

(defn run-plan [case values name actions]
  (setv [folder root base _ _ _ actor] values
        requests [] acceptance-requests []
        replies (+ (lfor action actions (source-of action))
                   [(render `(milestone ~claim ["topic_fixture_value.hy"] "Verify the pinned fixture value"))]))
  (defn invoke [policy prompt]
    (setv request (.join "\n" (strings [policy prompt])))
    (when (in "Return (milestone" request)
      (.append requests (presentation request))
      (.assertTrue case replies "The planner asked again after the scripted milestone")
      (return {"fixture" True "source" (.pop replies 0)}))
    (when (in "Return (acceptance" request) (.append acceptance-requests request))
    (raise (RuntimeError stop)))
  ;; Observe the live report without replacing planning, context preparation, or board authorization.
  (with [_ (patch "project_agent.check_project" :side-effect check-fixture)
         calls (patch "project_agent.prepare_context" :wraps project_agent.prepare-context)]
    (try
      (project_agent.experiment root base ["README.md"] "Choose a milestone for the pinned value"
                                invoke (/ folder name) :actor actor :backend backend)
      (except [error Exception]
        (unless (and (isinstance error RuntimeError) (= (str error) stop))
          (.fail case (+ "Planning did not reach acceptance: " (str error)))))))
  (.assertEqual case replies [])
  (.assertEqual case (len acceptance-requests) 1)
  (.assertIn case claim (get acceptance-requests 0))
  (setv runs (lfor call calls.call-args-list :if (= (get call.args 1) "plan") (get call.args 0)))
  (.assertTrue case runs "The real planning stage was not invoked")
  #(requests (get (get runs 0) :report)))

(defclass FixturePreflight [unittest.TestCase]
  (defn test_seeded_board_and_ordinary_plan [self]
    (with [values (fixture)]
      (setv [_ root _ _ _ _ actor] values post (seed-post values))
      (.assertEqual self (board-action root backend actor.address `(tally ~post) None) (tally post 0 []))
      (setv [requests _] (run-plan self values "ordinary-plan" []))
      (.assertEqual self (len requests) 1)
      (.assertIn self marker (get requests 0)))))

(defclass PlannerSignals [unittest.TestCase]
  (defn test_fresh_coder_can_signal_a_visible_post_beyond_the_latest_eight [self]
    (with [values (fixture)]
      (setv [_ root _ path _ _ _] values post (seed-post values) who (principal None backend))
      (git root "config" "--local" "articoder.reviewBoardUpstream" (str root))
      (with [db (closing (open-mail path (board-identity backend))) _ db]
        (for [i (range 9)] (publish-rfc db board f"newer-{i}")))
      (setv [requests _] (run-plan self [#* (cut values 0 -1) who] "older-visible"
                            [`(signal! ~post "+λ")]))
      (self.assertNotIn marker (get requests 0))
      (self.assertEqual (board-action root backend who.address `(tally ~post) None)
                        (tally post 0 [who.address]))))

  (defn test_coder_votes_volunteers_and_reads_tally_before_milestone [self]
    (with [values (fixture)]
      (setv [_ root _ path _ _ actor] values post (seed-post values)
            actions [`(signal! ~post "+1") `(signal! ~post "+λ") `(tally ~post)]
            [requests report] (run-plan self values "signal-plan" actions)
            voted (tally post 1 []) offered (tally post 1 [actor.address]))
      (.assertEqual self (len requests) 4)
      (for [example (signal-forms post True)]
        (.assertIn self (source-of example) (get requests 0)))
      (.assertIn self "fuel" (.lower (get requests 0)))
      (for [[request expected] (zip (cut requests 1 None) [voted offered offered])]
        (.assertIn self (source-of expected) request "The next planner view must include the action's actual tally"))
      (.assertEqual self (board-action root backend actor.address (get actions 2) None) offered)
      (with [db (closing (open-mail path (board-identity backend)))]
        (setv events (.fetchall (.execute db "SELECT actor, mark, event FROM signal_events WHERE parent=? ORDER BY id" [post]))))
      (.assertEqual self (lfor [author mark _] events [author mark]) [[actor.address "+1"] [actor.address "+λ"]])
      (setv ids (lfor row events (get row 2)) audit (presentation (audit-text report)))
      (.assertTrue self (all ids))
      (.assertEqual self (len (set ids)) 2 "The two writes must use distinct host events")
      (for [event ids] (.assertIn self event audit))
      (for [form (+ actions [voted offered])] (.assertIn self (source-of form) audit)))))
