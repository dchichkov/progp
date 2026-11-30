(import io logging sqlite3 threading unittest warnings)
(import contextlib [closing redirect-stderr])
(import pathlib [Path])
(import tempfile [TemporaryDirectory])
(import time [monotonic])
(import unittest.mock [patch])
(import audit project-agent)
(import project-ci :as ci)
(import project_fixture [check-fixture])
(import test_ci_queue_timing [timing-report])

(defn attempt [test checkout path stage locked release-before-write fault]
  (setv module "test_cheap_sum" output (io.StringIO) logger (logging.getLogger)
        handler (logging.StreamHandler output) alarm None finished None
        value None caught None receipt None)
  (with [writer (closing (sqlite3.connect path :check_same_thread False))]
    (when locked (.execute writer "BEGIN IMMEDIATE"))
    (defn sandbox [root modules [deadline None]]
      (nonlocal alarm finished)
      (setv result (project-agent.check-project root modules))
      (.assertTrue test (.get result "passed") (str result))
      (.assertEqual test (.get result "tests") 1)
      ;; unittest's elapsed time in its success log isn't part of this experiment.
      (when (in "log" result) (setv (get result "log") "one passing fixture case"))
      (when locked
        (if release-before-write
          (.rollback writer)
          (do
            ;; Bound even a regressed writer's wait without changing its timeout.
            (setv alarm (threading.Timer 3.0 writer.rollback))
            (.start alarm))))
      (setv finished (monotonic))
      (when (is-not fault None) (raise fault))
      result)
    (with [_ (patch "project_agent.check_project" :side-effect check-fixture)
           _ (patch.object ci "_check_sandbox" :new sandbox)
           _ (redirect-stderr output)
           notices (warnings.catch-warnings :record True)]
      (warnings.simplefilter "always")
      (.addHandler logger handler)
      (try
        (try
          (with [session (audit.project-check-session path stage)]
            (setv receipt session value (ci.check-project checkout [module])))
          (except [err Exception] (setv caught err)))
        (setv stopped (monotonic))
        (finally
          (.removeHandler logger handler)
          (when (is-not alarm None) (.cancel alarm) (.join alarm)))))
    (.assertIsNotNone test finished (str caught))
    (.assertIs test caught fault "Optional timing must neither introduce nor replace a CI exception")
    [value (- stopped finished)
     (.join " " [( .getvalue output) (str (lfor w notices (str w.message)))
                  (str receipt) (str (getattr caught "__notes__" []))])]))

(defn experiment [test preflight raises]
  (with [directory (TemporaryDirectory)]
    (setv root (Path directory) checkout (/ root "checkout") path (/ root "activity.sqlite3"))
    (.mkdir checkout)
    (.write-text (/ checkout "test_cheap_sum.hy")
      "(import unittest)\n(defclass Sum [unittest.TestCase]\n  (defn test_sum [self] (.assertEqual self (+ 2 3) 5)))\n")
    (audit.Journal (fn [policy prompt] None) path "fixture")
    (setv [expected _ _] (attempt test checkout path "baseline-ci" False False None)
          rows (get (timing-report test path) "checks"))
    (.assertTrue test (get expected "passed"))
    (.assertEqual test (len rows) 1)
    (for [key ["queue_wait_seconds" "sandbox_active_seconds"]]
      (.assertIn test key (get rows 0))
      (.assertIsInstance test (get rows 0 key) #(int float)))
    (setv fault (if raises (RuntimeError "fixture runner stopped") None)
          [actual tail diagnostic] (attempt test checkout path "acceptance" True preflight fault))
    (when (not raises) (.assertEqual test actual expected))
    (setv after (get (timing-report test path) "checks"))
    (if preflight
      (.assertEqual test (len after) 2)
      (do
        (.assertLess test tail 2.5 "The optional observer waited for the writer lock")
        (.assertEqual test after rows "A lost timing write must not appear as a sample")
        (.assertRegex test (.lower diagnostic) "timing|telemetry|measurement|database is locked"
          "The host got no diagnostic for the missing CI measurement")))))

(defclass FixturePreflight [unittest.TestCase]
  (defn test_runner_session_and_exception_contract [self]
    ;; Same separate writer, released at sandbox exit so both ordinary writes work.
    (for [raises [False True]] (experiment self True raises))))

(defclass TimingWriteLoss [unittest.TestCase]
  (defn test_locked_pass [self] (experiment self False False))
  (defn test_locked_exception [self] (experiment self False True)))