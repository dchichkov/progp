"""Checkout-bound process capabilities for checked programs."""
(import os re subprocess)
(import pathlib [Path])
(import run_budget [time-limit])

(defn _git-executable []
  ;; Prefer Homebrew Git: the macOS CI sandbox may not have access to Xcode,
  ;; and the system Git launcher can invoke xcode-select.
  (next (gfor path ["/opt/homebrew/opt/git/bin/git"
                    "/Library/Developer/CommandLineTools/usr/bin/git"
                    "/Applications/Xcode.app/Contents/Developer/usr/bin/git"]
              :if (os.access path os.X_OK) path)
        "/usr/bin/git"))

(defn _command [command args]
  (when (not (all (gfor arg args (and (is (type arg) str) (not (in (chr 0) arg))))))
    (raise (ValueError "process-lines arguments must be strings without NULs.")))
  (cond
    (= command "git")
    (do
      (when (not (and args (= (get args 0) "ls-files")))
        (raise (ValueError "process-lines only grants git ls-files.")))
      (setv paths (cut args 1 None)
            separated (and paths (= (get paths 0) "--")))
      (when separated (setv paths (cut paths 1 None)))
      (for [path paths]
        (when (or (not path) (.startswith path #( "/" ":"))
                  (and (not separated) (.startswith path "-"))
                  (in ".." (.split path "/")))
          (raise (ValueError "git ls-files requires project-relative pathspecs without options or pathspec magic."))))
      ;; NUL framing returns filenames unchanged, including whitespace.
      [[(_git-executable) "--git-dir=.git" "--work-tree=." "-c" "core.fsmonitor=false"
        "ls-files" "-z" "--" #* paths] (chr 0) "git ls-files"])
    (= command "printf")
    (do
      (when (not (and args (re.fullmatch r"(?:%s(?:\\n|\n))+" (get args 0))))
        (raise (ValueError "process-lines printf requires the fixed %s line format.")))
      [["/usr/bin/printf" #* args] (chr 10) "printf"])
    True (raise (ValueError "process-lines only grants git ls-files and printf."))))

(defn _process-lines [checkout command #* args]
  (setv [argv separator label] (_command command args))
  ;; Do not inherit Git index/config overrides or an executable search path.
  (setv env {"PATH" "/usr/bin:/bin" "LC_ALL" "C"
             "GIT_CONFIG_NOSYSTEM" "1" "GIT_CONFIG_GLOBAL" os.devnull
             "GIT_NO_LAZY_FETCH" "1"})
  (when (in "TMPDIR" os.environ)
    (setv (get env "TMPDIR") (get os.environ "TMPDIR")))
  (try
    (setv result (subprocess.run argv :cwd checkout :stdin subprocess.DEVNULL
                   :capture_output True :timeout (time-limit) :env env))
    (except [error subprocess.TimeoutExpired]
      (raise (ValueError f"Run wall-clock budget exhausted during process-lines ({label}).") :from error))
    (except [error OSError]
      (setv detail (cut (str error.strerror) 0 512))
      (raise (RuntimeError f"Could not run process-lines ({label}): {detail}") :from error)))
  (when result.returncode
    (setv detail (.strip (.decode (cut result.stderr 0 512) "utf-8" "replace")))
    (raise (RuntimeError f"process-lines ({label}) exited with status {result.returncode}; stderr: {(repr detail)}")))
  (time-limit)
  (if result.stdout
    (.split (.removesuffix (.decode result.stdout "utf-8" "surrogateescape") separator) separator)
    []))

(defn _as-list [value operation]
  (when (is value None) (return []))
  (when (not (isinstance value list))
    (raise (TypeError f"{operation} expects a list.")))
  value)

(defn _list-length [value]
  (len (_as-list value "length")))

(defn _list-car [value]
  (setv items (_as-list value "car"))
  (when items (get items 0)))

(defn process-bindings [checkout]
  "Return checked-program capabilities scoped to this checkout."
  (setv root (.resolve (Path checkout)))
  {"process-lines" (fn [command #* args] (_process-lines root command #* args))
   "length" _list-length
   "len" _list-length
   "count" _list-length
   "car" _list-car
   "first" _list-car})
