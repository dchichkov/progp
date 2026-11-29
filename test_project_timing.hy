(import unittest audit)
(import pathlib [Path])
(import tempfile [TemporaryDirectory])
(import time [monotonic])
(import unittest.mock [patch])
(import project_agent [run-check])

(defclass ProjectTiming [unittest.TestCase]
  (defn test_repeated_ci_stage_records_red_and_exception [self]
    (setv profile (getattr audit "timing_profile" None))
    (.assertTrue self (callable profile) "The read-only audit must expose timing-profile.")
    (with [folder (TemporaryDirectory)]
      (setv root (Path folder) path (str (/ root "activity.sqlite3"))
            journal (audit.Journal (fn [policy prompt] (.fail self "CI must not call the model.")) path "fixture")
            run {:checkout root :invoke journal :report {"requests" [] "steps" []}}
            stage "acceptance-ci" modules ["test_project_need"]
            red {"passed" False "failed" True "tests" 1 "log" "AssertionError" "code" 1}
            failure (RuntimeError "CI runner stopped")
            snapshots [] inner [] outer [])
      (defn check [checkout names]
        (setv started (monotonic))
        (try
          (.assertEqual self checkout root)
          (.assertEqual self names modules)
          (.append snapshots (lfor row (get (profile path) "checks")
                                   [(get row "stage") (get row "elapsed_seconds")]))
          (if (= (len snapshots) 1) (.copy red) (raise failure))
          (finally (.append inner (- (monotonic) started)))))
      (with [_ (patch "project_agent.check_project" :side_effect check)]
        (setv started (monotonic) result (run-check run stage modules))
        (.append outer (- (monotonic) started))
        (.assertEqual self result red "Timing must not change the returned CI evidence.")
        (setv started (monotonic))
        (with [caught (.assertRaises self RuntimeError)]
          (run-check run stage modules))
        (.append outer (- (monotonic) started))
        (.assertIs self caught.exception failure))
      (setv timing (profile path) checks (get timing "checks"))
      (.assertEqual self (get timing "calls") [])
      (.assertEqual self (lfor row checks (get row "stage")) [stage stage])
      (.assertEqual self (lfor row checks (get row "outcome")) ["red" "exception"])
      (.assertEqual self snapshots [[[stage None]] [[stage (get checks 0 "elapsed_seconds")] [stage None]]])
      (for [[row minimum maximum] (zip checks inner outer)]
        (setv elapsed (get row "elapsed_seconds"))
        (.assertIsNotNone self elapsed)
        (.assertLessEqual self minimum elapsed)
        (.assertLessEqual self elapsed maximum))))

  (defn test_runner_error_and_unavailable_timing_write [self]
    (with [folder (TemporaryDirectory)]
      (setv root (Path folder) path (/ root "activity.sqlite3")
            journal (audit.Journal None path "fixture")
            run {:checkout root :invoke journal :report {"requests" []}}
            invalid {"passed" False "failed" False "tests" 0 "log" "import error" "code" 1}
            green {"passed" True "failed" False "tests" 1 "log" "" "code" 0})
      (with [_ (patch "project_agent.check_project" :return-value invalid)]
        (.assertIs self (run-check run "reproduce" ["test_x"]) invalid))
      (.assertEqual self (get (audit.timing-profile path) "checks" 0 "outcome") "error")
      ;; Simulate an unavailable completion write after admission.
      (import contextlib [closing])
      (with [db (closing (.connect journal))]
        (.execute db "CREATE TRIGGER no_finish BEFORE UPDATE ON project_checks
                      BEGIN SELECT RAISE(ABORT, 'unavailable'); END"))
      (with [_ (patch "project_agent.check_project" :return-value green)]
        (.assertIs self (run-check run "regression-ci" ["test_x"]) green))
      (.assertIsNone self (get (audit.timing-profile path) "checks" -1 "elapsed_seconds")))))
