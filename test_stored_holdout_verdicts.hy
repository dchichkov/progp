(import inspect json subprocess sysconfig time unittest)
(import copy [deepcopy])
(import pathlib [Path])
(import tempfile [TemporaryDirectory])
(import unittest.mock [patch])
(import project_agent [digest])
(import project_fixture [check-fixture])
(import project_trials :as trials)
(import test_study_review :as witness)

(defn setUpModule [] (witness.setUpModule))

(defn read-report [path]
  (json.loads (.read-text path :encoding "utf-8")))

;; Run the real checked-value driver in the enclosing test sandbox.
(defn checked-transport [checkout modules program arguments * [request None] [deadline None]]
  (setv child (subprocess.run
    [(/ (Path (sysconfig.get-path "scripts")) "python3") "-B" "-c"
     "import hy, sys; hy.eval(hy.read(sys.argv.pop(1)), globals())" program #* arguments]
    :cwd checkout :input request :stdout subprocess.PIPE :stderr subprocess.STDOUT
    :encoding "utf-8" :errors "replace" :timeout 10))
  [child.returncode child.stdout])

(defn cell [row]
  #((get row "task") (get row "role") (get row "repeat")))

(defn suite-pin [row module function examples]
  (setv cases (lfor [ident argument expected] examples
                {"id" ident "args" [argument] "expected" expected})
        suite (json.dumps {"module" module "function" function "cases" cases} :sort-keys True))
  {"commit" (get row "commit") "suite" suite "suite_sha256" (digest suite)
   "case_ids" (lfor case cases (get case "id"))})

(defn tally [summary]
  (lfor index [3 4 5]
    (sum (gfor group (cut summary 1 None) (int (get group index 1))))))

(defclass VerificationCheckpoint [Exception])

(defclass StudyCase [unittest.TestCase]
  (defn external-study [self]
    (.assertTrue self (callable (getattr trials "verify" None)))
    (.assertIn self "external_holdout" (. (inspect.signature trials.verify) parameters))
    (setv store (Path (get (read-report witness.report-path) "store"))
          tmp (TemporaryDirectory))
    (.addCleanup self tmp.cleanup)
    (setv out (/ (Path tmp.name) "external") verify trials.verify save trials.save-report
          windows {} pins {} alternate [] clock [])

    (defn verify-pinned [repo task row started]
      (.assertEqual self (.get row "status") "published" (repr row))
      (when (not clock) (.append clock started))
      (setv key (cell row)
            module (. (Path (get task "file")) stem)
            function (get {"events" "unique_events" "windows" "coalesce"} module)
            examples (if (= module "events")
              [["first-occurrence" [4 2 4 3 2] [4 2 3]]
               ["empty" [] []]
               ["repeated-id" [7 7] [7]]]
              [["touching-and-disjoint" [[8 9] [1 3] [3 5]] [[1 3] [3 5] [8 9]]]
               ["empty" [] []]
               ["overlap" [[2 4] [3 6]] [[2 6]]]])
            pin (suite-pin row module function examples)
            (get pins key) pin)
      (when (not alternate)
        (setv failed (deepcopy row) bad-examples (deepcopy examples)
              (get bad-examples 0 2) []
              bad-pin (suite-pin failed module function bad-examples))
        (verify repo task failed started :external-holdout bad-pin)
        (.extend alternate [failed bad-pin]))
      (setv before (- (time.monotonic) started))
      (verify repo task row started :external-holdout pin)
      (setv (get windows key) #(before (- (time.monotonic) started))))

    ;; Keep the verifier's on-disk checkpoint without running either reader.
    (defn save-checkpoint [directory report]
      (save directory report)
      (when (= (len windows) 4) (raise (VerificationCheckpoint))))

    (try
      (with [_ (patch "project_agent.check_project" :side-effect check-fixture)
             _ (patch "project_trials.check_project" :side-effect check-fixture)
             _ (patch "project_ci._run_sandbox" :side-effect checked-transport)
             _ (patch "project_trials.verify" :new verify-pinned)
             _ (patch "project_trials.save_report" :new save-checkpoint)]
        (trials.study store out 1 None))
      (except [VerificationCheckpoint] None)
      (except [error Exception] (.fail self (+ "Fixture study failed: " (repr error)))))
    (.assertEqual self (len windows) 4)
    (setv path (/ out "report.json"))
    (.assertTrue self (.is-file path) (str path))
    (setv report (self.checked "Reload verification checkpoint" read-report path))
    (.assertEqual self (len (get report "trials")) 4)
    (.assertEqual self (len alternate) 2)
    (setv [failed bad-pin] alternate)
    (for [row (get report "trials")]
      (self.check-external-record row (get pins (cell row)) "passed" 0))
    (self.check-external-record failed bad-pin "holdout-failed" 1)
    #(path report windows failed store (get clock 0)))

  (defn check-external-record [self row pin status misses]
    (.assertEqual self (.get row "status") status (repr row))
    (setv evidence (.get row "holdout") ids (get pin "case_ids"))
    (.assertIsInstance self evidence dict)
    (.assertEqual self (.get evidence "commit") (get pin "commit"))
    (.assertEqual self (.get evidence "suite_sha256") (get pin "suite_sha256"))
    (.assertCountEqual self (.get evidence "executed_case_ids" []) ids)
    (.assertEqual self (.get evidence "passed_count") (- (len ids) misses)))

  (defn checked [self label operation #* args]
    (try (operation #* args)
      (except [error Exception] (.fail self (+ label ": " (repr error)))))))

(defclass FixturePreflight [StudyCase]
  (defn test_checkpoint_contains_four_verified_repairs_and_a_completed_failure [self]
    (self.external-study)))

(defclass StoredHoldoutVerdicts [StudyCase]
  (defn finalize [self path report store started ranking]
    ;; Complete only the report envelope; do not repair the stored trial rows.
    (setv finished (deepcopy report) [pins _] (trials.read-strategies store))
    (.update finished {"ranking" ranking
                       "transfer" (trials.transfer (get report "trials") (get report "tasks") pins)
                       "seconds" (- (time.monotonic) started)})
    (trials.save-report path.parent finished)
    (setv reloaded (read-report path))
    (.assertEqual self (get reloaded "trials") (get report "trials"))
    reloaded)

  (defn require-diagnostic [self operation #* args]
    (setv problem None)
    (try (operation #* args)
      (except [error Exception] (setv problem error)))
    (.assertIsInstance self problem ValueError (repr problem))
    (.assertRegex self (str problem) "(?i)holdout|verif|observ|verdict|passed.count|case"))

  (defn test_rank_and_report_read_the_stored_external_verdicts [self]
    (.assertTrue self (callable (getattr trials "rank" None)))
    (.assertTrue self (callable (getattr trials "study_summary" None)))
    (setv [path report windows failed store started] (self.external-study)
          rows (get report "trials") tasks (get report "tasks")
          ranking (self.checked "Rank must consume the unmodified stored external verdicts and observation times"
                                trials.rank rows tasks))
    (for [row rows]
      (setv observed (.get row "valid_observed_at_seconds") [before after] (get windows (cell row)))
      (.assertIn self (type observed) [int float] (repr row))
      (.assertLessEqual self before observed)
      (.assertLessEqual self observed after))
    (for [role trials.roles]
      (setv matching (lfor row rows :if (= (get row "role") role) row)
            ranked (get ranking "strategies" role))
      (.assertEqual self (get ranked "independent_passes") (len matching))
      (.assertEqual self (get ranked "first_valid_observed_at_seconds")
        (min (gfor row matching (get row "valid_observed_at_seconds")))))
    (setv finished (self.finalize path report store started ranking))
    (.assertEqual self (tally (self.checked "Summarize the stored external passes" trials.study-summary finished)) [4 0 0])

    (setv mixed (deepcopy report)
          (get mixed "trials") (lfor row rows (if (= (cell row) (cell failed)) failed row))
          mixed-rank (self.checked "Rank a completed external failure" trials.rank (get mixed "trials") tasks)
          mixed-report (self.finalize path mixed store started mixed-rank))
    (.assertEqual self (sum (gfor strategy (.values (get mixed-rank "strategies"))
                              (get strategy "independent_passes"))) 3)
    (.assertEqual self (tally (self.checked "Summarize a completed external failure" trials.study-summary mixed-report)) [3 1 0])

    (for [defect ["missing observation" "missing case evidence" "inconsistent pass count"]]
      (setv damaged (deepcopy finished) row (get damaged "trials" 0))
      (cond (= defect "missing observation") (.pop row "valid_observed_at_seconds")
            (= defect "missing case evidence") (.pop (get row "holdout") "executed_case_ids")
            True (setv (get row "holdout" "passed_count") 0))
      (with [(.subTest self :defect defect :reader "rank")]
        (self.require-diagnostic trials.rank (get damaged "trials") tasks))
      (with [(.subTest self :defect defect :reader "study-summary")]
        (self.require-diagnostic trials.study-summary damaged))))

  (defn test_legacy_two_test_verdicts_still_count [self]
    (setv report (read-report witness.report-path) rows (get report "trials")
          valid (lfor row rows :if (= (.get row "status") "passed") row))
    (.assertTrue self valid)
    (for [row valid]
      (.assertEqual self (get row "holdout" "tests") 2)
      (.assertIs self (get row "holdout" "passed") True))
    (setv ranking (self.checked "Rank legacy rows" trials.rank rows (get report "tasks")))
    (.assertEqual self (sum (gfor strategy (.values (get ranking "strategies"))
                              (get strategy "independent_passes"))) (len valid))
    (.assertEqual self (get (tally (self.checked "Summarize legacy rows" trials.study-summary report)) 0)
      (len valid))))
