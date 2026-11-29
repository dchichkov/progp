(import copy [deepcopy])
(import project_trials :as trials)
(import test_stored_holdout_verdicts :as fixture)

(defn setUpModule [] (fixture.setUpModule))

(defclass PassEvidenceFixture [fixture.StudyCase]
  (defn finalized-report [self]
    (.assertTrue self (callable (getattr trials "rank" None)))
    (.assertTrue self (callable (getattr trials "study_summary" None)))
    (setv [path checkpoint _windows _failed store started] (self.external-study)
          ranking (self.checked "Rank verified fixture rows" trials.rank
                    (get checkpoint "trials") (get checkpoint "tasks"))
          report (fixture.StoredHoldoutVerdicts.finalize self path checkpoint store started ranking)
          row (get report "trials" 0))
    (.assertEqual self (len (get report "strategies")) 2)
    (.assertEqual self (get row "status") "passed")
    (.assertIsInstance self (.get row "holdout") dict)
    (.assertIn self "holdout_seconds" row)
    report)

  (defn check-intact [self report]
    (.assertEqual self (self.checked "Rank intact report" trials.rank
                         (get report "trials") (get report "tasks"))
                     (get report "ranking"))
    (.assertEqual self (fixture.tally (self.checked "Summarize intact report" trials.study-summary report))
                     [4 0 0])))

(defclass FixturePreflight [PassEvidenceFixture]
  (defn test_finalized_report_supports_both_readers [self]
    (self.check-intact (self.finalized-report))))

(defclass MissingPassEvidence [PassEvidenceFixture]
  (defn test_both_readers_reject_a_pass_without_holdout_evidence [self]
    (setv original (self.finalized-report)
          malformed (deepcopy original)
          row (get malformed "trials" 0))
    (del (get row "holdout") (get row "holdout_seconds"))
    (for [[reader operation args]
          [["rank" trials.rank [(get malformed "trials") (get malformed "tasks")]]
           ["study-summary" trials.study-summary [malformed]]]]
      (with [_ (.subTest self :reader reader)]
        (setv problem None)
        (try (operation #* args)
          (except [error Exception] (setv problem error)))
        (.assertIsInstance self problem ValueError "A claimed pass without holdout evidence must be rejected")
        (setv message (str problem))
        (.assertRegex self message "(?i)hold[- ]?out")
        (.assertRegex self message "(?i)missing|lack|requir|absen|without|no\\b")
        (.assertIn self (get row "task") message)
        (.assertIn self (get row "role") message)
        (.assertRegex self message (+ r"\b" (str (get row "repeat")) r"\b"))))
    (self.check-intact original)))
