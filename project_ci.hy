(import hy json os signal subprocess sys sysconfig)
(import pathlib [Path])
(import tempfile [TemporaryDirectory TemporaryFile])
(import run_budget [time-limit])

;; Run in the candidate directory so imports resolve against the revision under test.
(setv runner (.removeprefix (hy.repr '(do
  (import json sys traceback unittest)
  (setv loader (unittest.TestLoader) summary {"tests" 0 "passed" False "failed" False})
  (try
    (setv suite (.loadTestsFromNames loader (cut sys.argv 1 None)))
    (when loader.errors (raise (ValueError (.join "\n" loader.errors))))
    (setv result (.run (unittest.TextTestRunner) suite)
          (get summary "tests") result.testsRun
          (get summary "passed") (and (> result.testsRun 0) (.wasSuccessful result)
                                      (not result.skipped) (not result.expectedFailures))
          (get summary "failed") (and (bool result.failures) (not result.errors)
                                      (not result.skipped) (not result.expectedFailures)
                                      (not result.unexpectedSuccesses)))
    (except [Exception] (traceback.print-exc)))
  (print (+ "\nARTICODER-RESULT " (json.dumps summary)) :flush True)
  (sys.exit (if (get summary "passed") 0 1)))) "'"))

(defn check-project [checkout modules]
  "Run candidate code in a fresh interpreter with a read-only checkout and private scratch space."
  (when (!= sys.platform "darwin")
    (raise (RuntimeError "Project CI currently requires macOS sandbox-exec.")))
  (with [folder (TemporaryDirectory) log (TemporaryFile)]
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
                     "(allow file-map-executable " paths ")"
                     "(allow signal (target self))(allow file-read* " paths ")"
                     "(allow file-write* (subpath " (json.dumps scratch) ") (literal \"/dev/null\"))")
          env {"PATH" "/opt/homebrew/opt/git/bin:/opt/homebrew/bin:/usr/bin:/bin"
               "HOME" scratch "TMPDIR" scratch "PYTHONDONTWRITEBYTECODE" "1"
               "GIT_CONFIG_NOSYSTEM" "1" "LC_ALL" "C" "PYTHONNOUSERSITE" "1"}
          command ["/usr/bin/sandbox-exec" "-p" profile (str python) "-m" "hy" "-c" runner #* modules])
    ;; Allow for interpreter startup within the remaining wall-clock allowance.
    (setv timeout (time-limit (if (= (len modules) 1) 60 (min 600 (max 180 (* 8 (len modules)))))))
    (with [child (subprocess.Popen command :cwd source :env env :stdin subprocess.DEVNULL
                                  :stdout log :stderr subprocess.STDOUT :start-new-session True)]
      (try (.wait child :timeout timeout)
           (except [subprocess.TimeoutExpired] (raise (RuntimeError f"Project CI timed out after {timeout}s running {(len modules)} test modules.")))
           (finally
             (try (os.killpg child.pid signal.SIGKILL) (except [ProcessLookupError] None)))))
    (.seek log (max 0 (- (.tell log) 10000)))
    (setv output (.decode (.read log) "utf-8" "replace")
          [diagnostic marker summary] (.rpartition output "\nARTICODER-RESULT "))
    (when (or (not marker) (not (in child.returncode [0 1])))
      (raise (RuntimeError (+ "The CI runner did not finish. " output))))
    (| (json.loads summary) {"code" child.returncode "log" diagnostic})))
