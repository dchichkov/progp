(import json subprocess tempfile unittest)
(import contextlib [closing nullcontext])
(import contextvars [ContextVar copy-context])
(import concurrent.futures [ThreadPoolExecutor])
(import math [isfinite])
(import pathlib [Path])
(import threading [Event Lock])
(import time [monotonic sleep])
(import unittest.mock [patch])
(import audit)
(import project-ci :as ci)

(setv first-module "test_parallel_ci"
      second-module "test_timing_cli_cache_coverage"
      private-log "private sandbox diagnostic: not timing data")

(defn timing-report [test path]
  (setv script (.resolve (Path audit.__file__))
        result (subprocess.run ["hy" (str script) (str path) "--timing"]
                               :capture_output True :text True :timeout 30))
  (.assertEqual test result.returncode 0 result.stderr)
  (try (setv report (json.loads result.stdout))
       (except [error json.JSONDecodeError] (.fail test (str error))))
  (.assertIsInstance test report dict)
  (.assertIn test "checks" report)
  (.assertIsInstance test (get report "checks") list)
  report)

(defn run-checks [test checkout attempt-scope]
  (setv role (ContextVar "fixture_ci_role")
        first-entered (Event) second-entered (Event) short-queued (Event)
        release-first (Event) release-second (Event) first-finished (Event)
        lock (Lock) intervals {} holder-submissions 0
        stage-timeout ci._stage-timeout)
  (defn limited-timeout [modules]
    (if (= (.get role) "expired") 0.25 (stage-timeout modules)))
  ;; Replace only the sandbox body. Submission, deadlines, cancellation,
  ;; aggregation and all measurement and journal code run in production.
  (defn sandbox [root modules deadline]
    (setv started (monotonic) tag (.get role) module (get modules 0))
    (.assertEqual test root checkout)
    (.assertEqual test (len modules) 1)
    (when (= tag "holder")
      (if (= module first-module)
          (do (.set first-entered) (.assertTrue test (.wait release-first 8)))
          (do (.set second-entered) (.assertTrue test (.wait release-second 8)))))
    (when (= tag "short") (sleep 0.02))
    (with [lock]
      (setv (get intervals #(tag module)) [started (monotonic)]))
    (when (and (= tag "holder") (= module first-module)) (.set first-finished))
    {"tests" 1 "passed" True "failed" False "code" 0 "log" private-log})
  (defn check [tag stage modules]
    (.set role tag)
    (with [_ (attempt-scope stage)] (ci.check-project checkout modules)))
  (defn launch [callers #* args]
    (.submit callers (. (copy-context) run) check #* args))
  (with [_ (patch.object ci "_check_sandbox" sandbox)
         _ (patch.object ci "_stage_timeout" limited-timeout)
         _ (ci.ci-workers 2)
         callers (ThreadPoolExecutor :max_workers 3)]
    (setv pool (get (.get ci._ci-scope) 0) submit pool.submit)
    (defn observe-submit [work #* args #** kwargs]
      (nonlocal holder-submissions)
      (when (= (.get role) "holder")
        (+= holder-submissions 1)
        (when (= holder-submissions 2)
          (.assertTrue test (.wait first-entered 5))
          ;; Give the first shard a head start so max(shard time) is not the union.
          (sleep 0.045)))
      (setv future (submit work #* args #** kwargs))
      (when (= (.get role) "short") (.set short-queued))
      future)
    (with [_ (patch.object pool "submit" observe-submit)]
      (try
        (setv holder (launch callers "holder" "baseline-ci" [first-module second-module]))
        (.assertTrue test (.wait first-entered 5))
        (.assertTrue test (.wait second-entered 5))
        (setv short (launch callers "short" "acceptance" [first-module]))
        (.assertTrue test (.wait short-queued 5))
        (setv expired (launch callers "expired" "acceptance" [second-module]))
        (with [(.assertRaisesRegex test RuntimeError "Project CI timed out running 1 test modules[.]")]
          (.result expired :timeout 5))
        (.assertFalse test (.done short))
        (.set release-first)
        (.assertTrue test (.wait first-finished 5))
        ;; Keep a tail on the second shard as well as their forced overlap.
        (sleep 0.045)
        (.set release-second)
        (setv short-result (.result short :timeout 5)
              holder-result (.result holder :timeout 5))
        (finally (.set release-first) (.set release-second)))))
  (.assertTrue test (get short-result "passed"))
  (.assertEqual test (get short-result "tests") 1)
  (.assertTrue test (get holder-result "passed"))
  (.assertEqual test (get holder-result "tests") 2)
  (.assertEqual test (set intervals)
    #{#("holder" first-module) #("holder" second-module) #("short" first-module)}
    "The expired check must never enter the sandbox")
  (setv [a-start a-end] (get intervals #("holder" first-module))
        [b-start b-end] (get intervals #("holder" second-module)))
  (.assertTrue test (< a-start b-start a-end b-end))
  [(- b-end a-start) (+ (- a-end a-start) (- b-end b-start))])

(defn experiment [test session]
  (with [directory (tempfile.TemporaryDirectory)]
    (setv path (/ (Path directory) "activity.sqlite3")
          source (.resolve (Path ci.__file__))
          journal (audit.Journal (fn [policy prompt] None) path "fixture"))
    (with [db (closing (.connect journal))]
      (.execute db "CREATE TABLE project_checks (started_at TEXT, stage TEXT, module_count INTEGER, seconds REAL, outcome TEXT)")
      (.execute db "INSERT INTO project_checks VALUES (?,?,?,?,?)"
                   [(audit.now) "legacy" 1 0.125 "pass"])
      (.commit db))
    (setv legacy (get (timing-report test path) "checks"))
    (.assertEqual test (len legacy) 1)
    (.assertEqual test (get legacy 0 "elapsed_seconds") 0.125)
    (defn attempt-scope [stage]
      (if (is session None) (nullcontext) (session path stage)))
    (setv [union summed] (run-checks test source.parent attempt-scope)
          report (timing-report test path))
    (.assertNotIn test private-log (json.dumps report))
    (.assertNotIn test (str source.parent) (json.dumps report))
    [legacy report union summed]))

(defclass FixturePreflight [unittest.TestCase]
  (defn test_shared_slots_deadline_and_audit_cli [self]
    (experiment self None)))

(defclass CIQueueTiming [unittest.TestCase]
  (defn test_timing_distinguishes_queued_expiry_from_sandbox_activity [self]
    (setv session (getattr audit "project_check_session" None))
    (.assertTrue self (callable session)
      "Provide audit.project_check_session(path, stage) to journal ordinary check-project attempts, including timeouts")
    (setv [legacy report union summed] (experiment self session)
          rows (get report "checks")
          queue "queue_wait_seconds" active "sandbox_active_seconds"
          old (lfor row rows :if (= (get row "stage") "legacy") row)
          holders (lfor row rows :if (= (get row "stage") "baseline-ci") row)
          shorts (lfor row rows :if (= (get row "stage") "acceptance") row))
    (.assertEqual self (len old) 1)
    (.assertEqual self (len holders) 1)
    (.assertEqual self (len shorts) 2)
    (for [row [(get legacy 0) (get old 0)]]
      (for [key [queue active]]
        (.assertIn self key row)
        (.assertIsNone self (get row key) "Unmeasured history is not zero seconds")))
    (for [row (+ holders shorts)]
      (for [key [queue active]]
        (.assertIn self key row)
        (setv value (get row key))
        (.assertIn self (type value) [int float])
        (.assertTrue self (isfinite value))
        (.assertTrue self (<= 0 value (get row "elapsed_seconds"))))
      (for [key ["code" "log" "path" "checkout" "modules"]]
        (.assertNotIn self key row)))
    (setv [expired passed] (sorted shorts :key (fn [row] (get row active)))
          holder (get holders 0))
    (.assertEqual self (get holder "module_count") 2)
    (for [row shorts] (.assertEqual self (get row "module_count") 1))
    (.assertNotEqual self (get expired "outcome") (get passed "outcome"))
    (.assertEqual self (get expired active) 0)
    (.assertGreater self (get expired queue) 0)
    (.assertAlmostEqual self (get expired queue) (get expired "elapsed_seconds") :delta 0.02)
    (.assertGreaterEqual self (get passed queue) (/ (get expired queue) 2))
    (.assertGreater self (get passed active) 0)
    (.assertGreaterEqual self (get holder active) (- union 0.005)
                         "Active time must cover both shard tails")
    (.assertLess self (get holder active) summed
                 "Overlapping sandbox time must not be counted twice")))

(when (= __name__ "__main__") (unittest.main))
