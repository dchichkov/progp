(import json os re shutil signal subprocess sys)
(import pathlib [Path])
(import tempfile [TemporaryDirectory TemporaryFile])

(defn check-project [checkout modules]
  "Run candidate code in a fresh interpreter with a read-only checkout and private scratch space."
  (when (!= sys.platform "darwin")
    (raise (RuntimeError "Project CI currently requires macOS sandbox-exec.")))
  (with [folder (TemporaryDirectory) log (TemporaryFile)]
    (setv scratch (str (.resolve (Path folder)))
          source (str (.resolve checkout))
          roots [source scratch "/usr" "/opt/homebrew" "/System" "/Library/Apple"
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
          command ["/usr/bin/sandbox-exec" "-p" profile (shutil.which "hy")
                   "-m" "unittest" #* modules])
    (with [child (subprocess.Popen command :cwd source :env env :stdin subprocess.DEVNULL
                                  :stdout log :stderr subprocess.STDOUT :start-new-session True)]
      (try (.wait child :timeout 60)
           (except [subprocess.TimeoutExpired] (raise (RuntimeError "Project CI timed out.")))
           (finally
             (try (os.killpg child.pid signal.SIGKILL) (except [ProcessLookupError] None)))))
    (.seek log (max 0 (- (.tell log) 10000)))
    (setv output (.decode (.read log) "utf-8" "replace")
          summary (re.search r"(?m)^Ran (\d+) tests? in " output)
          count (if summary (int (.group summary 1)) 0))
    {"code" child.returncode "tests" count "log" output
     "passed" (and (= child.returncode 0) (> count 0) (bool (re.search r"(?m)^OK$" output)))
     "failed" (and (= child.returncode 1) (> count 0)
                   (bool (re.search r"(?m)^FAILED \((?:failures|errors)=" output)))}))
