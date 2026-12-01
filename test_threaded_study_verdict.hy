(import hy json project_trials)
(import agent_forms [source-of])
(import test_study_usage_context [StudyUsageFixture])
(import test_run_usage_review [private-prompt private-reply private-mail])

(defclass ThreadedStudyFixture [StudyUsageFixture]
  (defn setUp [self]
    (.setUp (super))
    (setv self.unselected (self.open-board (/ self.root "unselected.sqlite3")))
    (self.seed-board self.unselected)
    (self.assess self.journal self.unselected self.reviewer self.topic)
    (setv self.unselected-finding
      (self.one-finding self.unselected self.reviewer self.topic)))

  (defn rows [self board]
    (setv cursor (.execute board "SELECT * FROM messages ORDER BY id")
          columns (lfor item cursor.description (get item 0)))
    (lfor row cursor (dict (zip columns row))))

  (defn finding-id [self board finding]
    (setv matches (lfor row (self.rows board)
      :if (= (hy.read (get row "body")) finding)
      (get row "id")))
    (.assertEqual self (len matches) 1)
    (get matches 0))

  (defn parent [self row]
    (next (gfor key ["parent_id" "parent" "parent_message_id"
                     "reply_to_id" "reply_to" "reply_to_message_id"
                     "in_reply_to" "in_reply_to_id"]
      :if (in key row) (get row key)) None))

  (defn post [self board path [run-ref None]]
    (setv before (self.rows board) publish (self.publisher))
    (try
      (publish path board self.reviewer self.topic (self.grant path)
        :run-ref run-ref)
      (except [err Exception] (.fail self (+ "Study review failed: " (str err)))))
    (setv after (self.rows board))
    (.assertEqual self (cut after 0 (len before)) before)
    (cut after (len before) None))

  (defn check-post [self rows report [finding None] [parent None] [absent #()]]
    (.assertEqual self (len rows) 1 "A completed study posts exactly one verdict")
    (setv row (get rows 0) body (get row "body")
          summary (hy.as-model (self.summary report))
          actual (hy.as-model (hy.read body)))
    (.assertEqual self (get row "destination") (source-of self.topic))
    (if (is finding None)
      (.assertEqual self actual summary)
      (.assertIn self actual
        [summary (hy.models.Expression (+ (list summary) [finding]))]
        "Threading must preserve the verified study summary"))
    (for [secret (+ [private-prompt private-reply private-mail
                     (str self.journal-path)] (list absent))]
      (.assertNotIn self secret body))
    (.assertEqual self (self.parent row) parent
      "A selected verdict must reply to the exact readable finding, not just its topic"))

  (defn refs [self]
    (lfor marker (sorted (.rglob self.root ".git"))
      [(str marker) (project_trials.git marker.parent
        "for-each-ref" "--format=%(refname) %(objectname)")])))

(defclass FixturePreflight [ThreadedStudyFixture]
  (defn test_completed_study_review_and_finding_fixture [self]
    (self.finding-id self.allowed self.current)
    (self.finding-id self.board self.hidden)
    (setv [path report _ _] self.control-study)
    (self.check-post (self.post self.unselected path) report)
    (self.check-post
      (self.post self.board path (str (get self.hidden 3))) report
      :absent [(str (get self.hidden 3))])))

(defclass ThreadedStudyVerdictTest [ThreadedStudyFixture]
  (defn test_operator_selected_finding_gets_verified_verdicts_once [self]
    (setv [win-path win-report win-calls win-verdicts] self.allowed-study
          [loss-path loss-report loss-calls loss-verdicts] self.control-study
          parent (self.finding-id self.allowed self.current)
          selected (str (get self.current 3))
          unrelated (str (get self.allowed-other 3))
          hidden (str (get self.hidden 3))
          before-refs (self.refs)
          reports (lfor path [win-path loss-path] (.read-bytes path)))
    (.assertNotEqual self parent (self.finding-id self.allowed self.allowed-other))
    (.assertGreater self win-calls 0)
    (.assertEqual self win-calls loss-calls)
    (.assertTrue self (any (gfor row (get win-report "trials")
      (is (.get (or (.get row "holdout") {}) "passed") True)))
      "The paired report must include a verified win")
    (.assertTrue self (any (gfor row (get loss-report "trials")
      (and (= (get row "status") "holdout-failed")
           (is (.get (or (.get row "holdout") {}) "passed") False))))
      "The paired report must retain a verified loss")
    (print "Recorded calls and verdicts:" win-calls win-verdicts loss-calls loss-verdicts)
    (self.check-post (self.post self.unselected win-path) win-report
      :absent [(str (get self.unselected-finding 3))])
    (self.check-post (self.post self.board loss-path hidden) loss-report
      :absent [hidden (str (get self.control-other 3))])
    (for [[path report] [[win-path win-report] [loss-path loss-report]]]
      (self.check-post (self.post self.allowed path selected) report
        :finding self.current :parent parent :absent [unrelated])
      (.assertEqual self (self.post self.allowed path selected) []
        "Replaying completion must not post another verdict"))
    (.assertEqual self (lfor path [win-path loss-path] (.read-bytes path)) reports
      "Review must not rewrite the verified outcomes")
    (.assertEqual self (self.refs) before-refs
      "Posting a verdict must not publish or promote a losing code candidate")
    (setv incomplete (/ self.root "unfinished-threaded-study.json")
          payload (dict loss-report)
          publish (self.publisher)
          before (self.rows self.allowed))
    (del (get payload "ranking"))
    (.write-text incomplete (json.dumps payload))
    (with [(self.assertRaises ValueError)]
      (publish incomplete self.allowed self.reviewer self.topic
        (self.grant incomplete) :run-ref selected))
    (.assertEqual self (self.rows self.allowed) before
      "An operator-selected finding cannot substitute for completion evidence")))
