(import hy json os signal subprocess sys sysconfig)
(import concurrent.futures [FIRST_EXCEPTION Future ThreadPoolExecutor wait])
(import contextlib [contextmanager nullcontext])
(import contextvars [ContextVar copy-context])
(import copy [deepcopy])
(import threading [Lock])
(import time [monotonic])
(import pathlib [Path])
(import tempfile [TemporaryDirectory TemporaryFile])
(import run_budget [time-limit])

;; Run in the candidate directory so imports resolve against the revision under test.
(setv runner (.removeprefix (hy.repr '(do
  (import json sys traceback unittest)
  (setv loader (unittest.TestLoader) summary {"tests" 0 "passed" False "failed" False})
  (try
    (setv names (cut sys.argv 1 None)
          suite (.loadTestsFromNames loader names))
    (when loader.errors (raise (ValueError (.join "\n" loader.errors))))
    (setv setup-classes (lfor name names :if (in name sys.modules)
                           (.get (vars (get sys.modules name)) "FixturePreflight"))
          result (.run (unittest.TextTestRunner) suite)
          clean (and (.wasSuccessful result) (not result.skipped) (not result.expectedFailures))
          (get summary "tests") result.testsRun
          (get summary "passed") (and (> result.testsRun 0) clean)
          (get summary "failed") (and (bool result.failures) (not result.errors)
                                      (not result.skipped) (not result.expectedFailures)
                                      (not result.unexpectedSuccesses)))
    ;; Use the loaded class identity, including for decorated classes and subtests.
    (when (and (get summary "failed") (any (gfor cls setup-classes (isinstance cls type))))
      (setv setup-ids (set (map id setup-classes))
            fixture-failures (lfor [case _] result.failures
                               (in (id (type (if (isinstance case unittest.case._SubTest)
                                                 case.test_case case))) setup-ids))
            (get summary "behavior_failed") (not (all fixture-failures)))
      (when (any fixture-failures)
        (setv (get summary "fixture_failed") True)))
    (when (and (= result.testsRun 0) clean (= (.countTestCases suite) 0))
      (setv (get summary "_empty") True))
    (except [Exception] (traceback.print-exc)))
  (print (+ "\nARTICODER-RESULT " (json.dumps summary)) :flush True)
  (sys.exit (if (get summary "passed") 0 1)))) "'"))

(setv _ci-scope (ContextVar "articoder_project_ci_scope" :default None))

(defn [contextmanager] ci-workers [n]
  "Share up to n CI subprocess slots across this run and its project forks."
  (when (or (isinstance n bool) (not (isinstance n int)) (< n 1))
    (raise (ValueError "CI workers must be a positive integer.")))
  (with [pool (ThreadPoolExecutor :max_workers n)]
    (setv token (.set _ci-scope [pool n]))
    (try (yield)
         (finally (.reset _ci-scope token)))))

(defn _stage-timeout [modules]
  (if (= (len modules) 1) 60 (min 600 (max 180 (* 8 (len modules))))))

(defn baseline-runner-settings [modules]
  "Collect host launch inputs for an in-memory comparison signature."
  (import hashlib)
  (setv scope (.get _ci-scope) source (.resolve (Path __file__)))
  [(str source) (.hexdigest (hashlib.sha256 (.read-bytes source))) runner
   sys.executable sys.version sys.base_prefix (sysconfig.get-platform)
   (time-limit (_stage-timeout modules)) (if scope (get scope 1) None)])

(defn _timed-out [modules]
  (RuntimeError f"Project CI timed out running {(len modules)} test modules."))

(defn _remaining [deadline modules]
  (setv seconds (- deadline (monotonic)))
  (when (<= seconds 0) (raise (_timed-out modules)))
  seconds)

(setv _baseline-scope (ContextVar "articoder_project_baseline_scope" :default None))

(defn [contextmanager] share-baselines []
  "Share pinned baseline results with forks of this invocation."
  (setv lock (Lock) scope [lock {}] token (.set _baseline-scope scope))
  (try (yield)
       (finally
         ;; Copied contexts can retain the binding after this scope exits.
         (with [lock] (setv (get scope 1) None))
         (.reset _baseline-scope token))))

(defn shared-baseline [make-key modules compute record]
  (setv scope (.get _baseline-scope))
  (when (is scope None) (return (compute)))
  (setv pin (make-key) workers (.get _ci-scope)
        key (when (is-not pin None) #(pin (when workers (get workers 1))))
        lock (get scope 0) kind "executed")
  (with [lock]
    (setv entries (get scope 1))
    (when (and (is-not entries None) (is-not key None))
      (setv future (.get entries key))
      (if (is future None)
          (setv future (Future) (get entries key) future)
          (setv kind (if (.done future) "reused" "joined")))))
  (when (is entries None) (return (compute)))
  (when (is key None)
    (record kind)
    (return (compute)))
  (when (!= kind "executed")
    (record kind)
    (when (= kind "joined")
      (setv [done pending] (wait [future] :timeout (time-limit (_stage-timeout modules))))
      (when pending (raise (_timed-out modules))))
    (return (deepcopy (.result future))))
  (try
    (record kind)
    (setv result (compute) saved (deepcopy result) green (is (get saved "passed") True))
    (except [error BaseException]
      (with [lock]
        (del (get entries key))
        (.set-exception future error))
      (raise)))
  (with [lock]
    (when (not green) (del (get entries key)))
    (.set-result future saved))
  result)

(defn _run-sandbox [checkout modules program arguments [deadline None] [request None]]
  "Run candidate code in a fresh interpreter with a read-only checkout and private scratch space."
  (when (!= sys.platform "darwin")
    (raise (RuntimeError "Project CI currently requires macOS sandbox-exec.")))
  (with [folder (TemporaryDirectory) log (TemporaryFile)
         stdin (if (is request None) (nullcontext subprocess.DEVNULL) (TemporaryFile))]
    (when (is-not request None)
      (.write stdin (.encode request "utf-8"))
      (.seek stdin 0))
    (setv scratch (str (.resolve (Path folder)))
          source (str (.resolve checkout))
          python (/ (Path (sysconfig.get-path "scripts")) "python3")
          roots [source scratch (sysconfig.get-path "purelib") (sysconfig.get-path "platlib")
                 (str (/ (Path sys.prefix) "pyvenv.cfg")) (str (.resolve python))
                 "/usr" "/opt/homebrew" "/System" "/Library/Apple"
                 "/private/etc" "/bin" "/sbin" "/dev/null" "/dev/urandom" "/dev/random"]
          paths (.join " " (gfor path roots (+ "(subpath " (json.dumps path) ")")))
          profile (+ "(version 1)(deny default)(import \"system.sb\")"
                     "(allow process-fork process-exec sysctl-read file-read-metadata)"
                     ;; Subprocess can enumerate its open descriptors before exec.
                     "(allow file-read-data (literal \"/dev/fd\"))"
                     "(allow file-map-executable " paths ")"
                     "(allow signal (target self))(allow file-read* " paths ")"
                     "(allow file-write* (subpath " (json.dumps scratch) ") (literal \"/dev/null\"))")
          env {"PATH" "/opt/homebrew/opt/git/bin:/opt/homebrew/bin:/usr/bin:/bin"
               "HOME" scratch "TMPDIR" scratch "PYTHONDONTWRITEBYTECODE" "1"
               "GIT_CONFIG_NOSYSTEM" "1" "LC_ALL" "C" "PYTHONNOUSERSITE" "1"}
          command ["/usr/bin/sandbox-exec" "-p" profile (str python) "-m" "hy" "-c" program #* arguments])
    ;; Allow for interpreter startup within the remaining wall-clock allowance.
    (setv timeout (if (is deadline None)
                      (time-limit (_stage-timeout modules))
                      (_remaining deadline modules)))
    (with [child (subprocess.Popen command :cwd source :env env :stdin stdin
                                  :stdout log :stderr subprocess.STDOUT :start-new-session True)]
      (try (when (is-not deadline None) (setv timeout (_remaining deadline modules)))
           (.wait child :timeout timeout)
           (except [subprocess.TimeoutExpired] (raise (RuntimeError f"Project CI timed out after {timeout}s running {(len modules)} test modules.")))
           (finally
             (try (os.killpg child.pid signal.SIGKILL) (except [ProcessLookupError] None)))))
    (.seek log (max 0 (- (.tell log) 10000)))
    [child.returncode (.decode (.read log) "utf-8" "replace")]))

(defn _check-sandbox [checkout modules [deadline None]]
  (setv [code output] (_run-sandbox checkout modules runner modules :deadline deadline)
        [diagnostic marker summary] (.rpartition output "\nARTICODER-RESULT "))
  (when (or (not marker) (not (in code [0 1])))
    (raise (RuntimeError (+ "The CI runner did not finish. " output))))
  (| (json.loads summary) {"code" code "log" diagnostic}))

(setv _value-runner (.removeprefix (hy.repr '(do
  (import importlib json sys)
  (setv args (json.load sys.stdin)
        [module function] (cut sys.argv 1 None)
        call (getattr (importlib.import-module module) function)
        value (call #* args))
  (print (+ "\nARTICODER-VALUE " (json.dumps value :allow-nan False)) :flush True))) "'"))

(defn run-holdout-case [checkout module function args]
  "Call candidate code in isolation; its only response is an untrusted JSON value."
  (setv [code output] (_run-sandbox checkout [module] _value-runner [module function]
                        :request (json.dumps args :allow-nan False))
        [_ marker payload] (.rpartition output "\nARTICODER-VALUE "))
  (when (or (!= code 0) (not marker))
    (raise (RuntimeError "The candidate did not return a holdout value.")))
  (json.loads payload))

(defn _shard-status [result]
  (setv code (get result "code") passed (get result "passed") failed (get result "failed"))
  (cond
    (and (= (get result "tests") 0) (= code 1) (is passed False) (is failed False)
         (is (.get result "_empty") True)) "empty"
    (<= (get result "tests") 0) "invalid"
    (and (= code 0) (is passed True) (is failed False)) "passed"
    (and (= code 1) (is passed False) (is failed True)) "failed"
    True "invalid"))

(defn _combine-shards [results]
  (setv statuses (lfor result results (_shard-status result))
        clean (all (gfor status statuses (in status ["passed" "empty"])))
        passed (and clean (in "passed" statuses))
        failed (and (in "failed" statuses) (not (in "invalid" statuses)))
        ;; Prefer actionable logs when a shard fails or is invalid.
        logs (lfor [result status] (zip results statuses)
                   :if (or clean (in status ["failed" "invalid"])) (get result "log"))
        share (max 1 (// 10000 (max 1 (len logs)))))
  (| {"tests" (sum (gfor result results (get result "tests")))
      "passed" passed "failed" failed "code" (if passed 0 1)
      "log" (cut (.join "\n" (gfor log logs (cut log (- share) None))) 0 10000)}
     (if (any (gfor result results (in "behavior_failed" result)))
       {"behavior_failed" (and failed (any (gfor [result status] (zip results statuses)
                                           (.get result "behavior_failed" (= status "failed")))))}
       {})
     (if (and failed (any (gfor result results (is (.get result "fixture_failed") True))))
       {"fixture_failed" True}
       {})))

(defn _public-result [result]
  (.pop result "_empty" None)
  result)

(defn _active-seconds [spans started stopped]
  "Measure the union of sandbox calls, clipped to the attempt window."
  (setv covered-until started seconds 0.0)
  (for [[entered exited] (sorted spans)]
    (setv left (max covered-until entered) right (min stopped exited))
    (when (> right left)
      (+= seconds (- right left))
      (setv covered-until right)))
  (min seconds (- stopped started)))

(defn check-project [checkout modules]
  "Check the requested modules, sharing subprocess slots when CI workers are configured."
  (import audit [now project-check-recorder])
  (setv record (.get project-check-recorder))
  (when (is record None) (return (_check-project checkout modules _check-sandbox)))
  (setv started-at (now) started (monotonic) modules (list modules)
        spans [] dispatched [] outcome "error")
  (defn sandbox [#* args]
    (setv entered (monotonic))
    (try
      (_check-sandbox #* args)
      (finally (.append spans #(entered (monotonic))))))
  (try
    (setv result (_check-project checkout modules sandbox dispatched)
          outcome (cond (.get result "passed") "pass" (.get result "failed") "fail" True "invalid"))
    (return result)
    (finally
      (setv stopped (monotonic)
            first-entry (min (gfor [entered _] spans entered) :default stopped)
            ;; Initial dispatch wait ends at the first sandbox entry, or at
            ;; attempt completion if every submitted shard was cancelled.
            queue (if dispatched (max 0.0 (- (min first-entry stopped) (get dispatched 0))) 0.0))
      (record started-at (len modules) (- stopped started) outcome queue
              (_active-seconds spans started stopped)))))

(defn _check-project [checkout modules sandbox [dispatched None]]
  (setv scope (.get _ci-scope))
  (when (is scope None) (return (_public-result (sandbox checkout modules))))
  (setv [pool n] scope
        modules (list modules)
        deadline (+ (monotonic) (time-limit (_stage-timeout modules)))
        count (if (= n 1) 1 (max 1 (min (* 2 n) (len modules))))
        futures [])
  (try
    (for [i (range count)]
      (setv context (copy-context))
      (when (and (= i 0) (is-not dispatched None))
        (.append dispatched (monotonic)))
      (.append futures (.submit pool context.run sandbox
                                checkout (cut modules i None count) deadline)))
    (setv [done pending] (wait futures :timeout (_remaining deadline modules)
                               :return_when FIRST_EXCEPTION)
          results (lfor future futures :if (in future done) (.result future)))
    (when pending (raise (_timed-out modules)))
    (except [BaseException]
      ;; Cancel queued work first; running sandboxes keep the same deadline.
      (wait (lfor future futures :if (not (.cancel future)) future))
      (raise)))
  (if (= count 1) (_public-result (get results 0)) (_combine-shards results)))
