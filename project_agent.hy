(require coder [defagent])
(import argparse hashlib json os subprocess time)
(import hy.models [Expression Integer])
(import pathlib [Path])
(import tempfile [TemporaryDirectory])
(import git_publish [git publish-branch])
(import inference [meter standard])
(import project_ci [check-project])
(import project_forms [acceptance context-paths edits literal milestone parts read-response])
(import repo_files [project-root read-file snapshot])
(import runtime [sol-client])

(setv policy (dict standard :cache_key "articoder-project-v1")
      default-goal "Choose one small, missing, testable capability from the project documents."
      syntax "Return one bare Lisp form. Use double-quoted strings, escaping embedded quotes and newlines.")

(defn ask [run stage contract context]
  (setv prompt (.join "\n" [syntax contract (json.dumps context :ensure_ascii False)])
        start (time.monotonic))
  (when (> (len (.encode prompt)) 98304) (raise (ValueError "Selected context exceeds 96 KiB.")))
  (setv reply ((get run :invoke) policy prompt)
        cost (meter reply policy)
        receipt (| reply {"stage" stage "seconds" (- (time.monotonic) start) "estimated_usd" cost}))
  (.append (get run :report "requests") receipt)
  (when (in "error" reply) (raise (RuntimeError (get reply "error"))))
  (when (is cost None) (raise (RuntimeError "Missing inference price or usage.")))
  (read-response (get reply "source")))

(defn checked [root modules]
  (setv evidence (check-project root modules))
  (when (not (or (get evidence "passed") (get evidence "failed")
                 (and (= (.get evidence "code") 1)
                      (any (gfor tag ["SyntaxError:" "PrematureEndOfInput:" "LexException:" "HyMacroExpansionError:"]
                                 (in tag (get evidence "log")))))))
    (raise (RuntimeError (+ "CI did not complete a test run. " (get evidence "log")))))
  evidence)

(defn attempt! [run root context selected name modules baseline-count]
  (setv report (get run :report) attempts (get report "attempts")
        proposal (ask run "edit"
          "Return (edits (replace \"selected/path.hy\" \"unique exact old text\" \"new text\") (create \"new.hy\" \"full text\" ) ...). Use only the edits needed. Existing tests and the acceptance test are frozen. Each attempt starts from the supplied sources."
          (| context {"previous_attempts" attempts}))
        changes (edits proposal root selected name)
        attempt {"files" (list changes) "edits" (get report "requests" -1 "source")})
  (.append attempts attempt)
  (for [[path value] (.items changes)] (.write-bytes (/ root path) (.encode value)))
  (setv target (checked root [(. (Path name) stem)]) (get attempt "acceptance") target)
  (when (get target "passed")
    (setv regression (checked root modules) (get attempt "regressions") regression)
    (when (and (get regression "passed") (= (get regression "tests") baseline-count))
      (return (list changes))))
  (for [path changes]
    (if (in path selected)
        (.write-bytes (/ root path) (.encode (get selected path)))
        (.unlink (/ root path))))
  None)

(defn choose-milestone [run intent files]
  (setv contract "Return (milestone \"one observable capability with acceptance criterion\" [\"file.hy\" ...] \"next goal\"). Select up to six tracked files needed for the change and its Hy unittest."
        context (| intent {"tracked_files" files})
        form (ask run "plan" (+ contract " To inspect code before deciding, you may first return (inspect [\"path.hy\" ...]).") context))
  (when (and (isinstance form Expression) form (= (get form 0) 'inspect))
    (setv [selection] (parts form 'inspect 1)
          paths (context-paths selection files)
          (get run :report "inspected") paths
          form (ask run "plan" contract (| context {"sources" (dfor p paths p (read-file run p))}))))
  (milestone form files))

(defn prove-gap! [run context]
  (setv root (get run :checkout) report (get run :report) feedback {})
  (for [_ (range 2)]
    (try
      (setv [name source] (acceptance (ask run "test"
        "Return (acceptance \"test_feature_name.hy\" \"Hy unittest source\"). Exercise the milestone using real project values. Put imports of new functionality inside test methods so unittest runs the test. No mocks of the behavior, skips or expected failures."
        (| context feedback)) root))
      (except [error ValueError]
        (setv feedback {"test_error" (str error)}) (continue)))
    (.write-bytes (/ root name) (.encode source))
    (setv red (checked root [(. (Path name) stem)]) (get report "red") red (get report "test") name)
    (when (and (get red "failed") (not (in "unittest.loader._FailedTest" (get red "log")))
               (not (in "SyntaxError:" (get red "log"))))
      (return [name (| context {"acceptance" source "failure" (get red "log")})]))
    (.unlink (/ root name))
    (setv feedback {"previous_test" source "test_error" (get red "log")})
    (.append (.setdefault report "rejected_tests" []) feedback))
  (raise (ValueError "Could not demonstrate the missing behavior in two acceptance-test attempts.")))

(defn baseline! [run files]
  (setv modules (lfor path files :if (and (not (in "/" path)) (.startswith path "test_")
                                          (in (. (Path path) suffix) [".hy" ".py"])) (. (Path path) stem)))
  (when (not modules) (raise (ValueError "No existing top-level unittest modules in this project.")))
  (setv baseline (checked (get run :checkout) modules) (get run :report "baseline") baseline)
  (when (not (get baseline "passed")) (raise (ValueError "Existing regressions fail on the base commit.")))
  modules)

(defn verified-patch! [run context name modules]
  (setv report (get run :report) root (get run :checkout))
  (for [_ (range 2)]
    (try (setv changed (attempt! run root context (get context "sources") name modules (get report "baseline" "tests")))
         (except [error ValueError]
           (.append (get report "attempts") {"rejected" (str error)}) (continue)))
    (when changed
      (git root "add" "--" name #* changed)
      (setv patch (.decode (subprocess.check-output ["git" "-C" (str root) "diff" "--no-ext-diff"
                                                     "--no-textconv" "--cached" "--binary"])))
      (git root "read-tree" (get report "base"))
      (git root "apply" "--cached" "--check" "-" :data patch)
      (return patch)))
  (raise (ValueError "Two edit attempts exhausted without passing CI.")))

(defn critique [run guidelines plan patch]
  (setv [sentence score] (parts (ask run "review"
    "Apply GUIDELINES.md to the finished change. Return (review \"one sentence grounded in a specific detail\" score) with an integer score from 1 to 10."
    {"guidelines" guidelines "milestone" plan "patch" patch}) 'review 2))
  (when (not (and (isinstance score Integer) (<= 1 score 10))) (raise (ValueError "Invalid review score.")))
  {"sentence" (literal sentence) "score" (int score)})

(defagent project-coder [run goal]
  (setv files (sorted (get run :snapshot :entries))
        docs (dfor path (get run :report "documents") path (read-file run path))
        intent {"goal" goal "documents" docs}
        modules (baseline! run files)
        plan (choose-milestone run intent files)
        (get run :report "milestone") plan
        sources (dfor path (get plan "files") path (read-file run path))
        [name context] (prove-gap! run (| intent {"milestone" plan "sources" sources}))
        patch (verified-patch! run context name modules))
  (when (in "GUIDELINES.md" docs)
    (setv (get run :report "review") (critique run (get docs "GUIDELINES.md") plan patch)))
  patch)

(defn digest [value] (.hexdigest (hashlib.sha256 (.encode value))))

(defn publish-patch [root base branch patch message]
  (when (!= branch (git root "check-ref-format" "--branch" branch))
    (raise (ValueError "Expected a literal local branch name.")))
  (with [folder (TemporaryDirectory)]
    (setv env (| (dict os.environ) {"GIT_INDEX_FILE" (str (/ (Path folder) "index"))}))
    (git root "read-tree" base :env env)
    (git root "apply" "--cached" "--whitespace=nowarn" "-" :data patch :env env)
    (publish-branch root (+ "refs/heads/" branch) base (git root "write-tree" :env env) message)))

(defn experiment [root ref docs goal invoke out [after None] [branch None]]
  (setv tree (snapshot root ref) base (get tree :commit)
        documents (if (is docs None)
                      (lfor path ["README.md" "GUIDELINES.md"] :if (in path (get tree :entries)) path)
                      docs))
  (when (not documents) (raise (ValueError "Specify a tracked project document with --doc.")))
  (.mkdir out :parents True :exist_ok False)
  (setv report {"base" base "documents" documents "goal" goal "policy" policy
                "requests" [] "attempts" [] "status" "failed"})
  (try
    (with [folder (TemporaryDirectory)]
      (setv checkout (/ (.resolve (Path folder)) "checkout"))
      (git root "clone" "--quiet" "--no-local" "--no-checkout" "--" (str (get tree :root)) (str checkout))
      (git checkout "checkout" "--quiet" "--detach" base)
      (when after
        (setv prior (json.loads (.read-text after)) patch (.decode (.read-bytes (/ after.parent "change.patch"))))
        (when (or (!= (.get prior "status") "passed") (!= (digest patch) (.get prior "patch_sha256")))
          (raise (ValueError "Previous report requires its verified patch.")))
        (git checkout "merge-base" "--is-ancestor" (get prior "base") base)
        (git checkout "apply" "--reverse" "--check" "-" :data patch)
        (setv goal (get prior "milestone" "next_goal") (get report "goal") goal
              (get report "previous_patch") (digest patch)))
      (setv patch (project-coder {:snapshot tree :checkout checkout :invoke invoke :report report} goal))
      (.write-bytes (/ out "change.patch") (.encode patch))
      (setv (get report "patch_sha256") (digest patch) (get report "status") "passed")
      (when branch
        (setv (get report "commit") (publish-patch root base branch patch (get report "milestone" "claim"))
              (get report "branch") branch)))
    (except [error [OSError ValueError RuntimeError subprocess.SubprocessError]]
      (setv (get report "error") (str error)))
    (finally
      (setv (get report "estimated_usd")
            (sum (gfor item (get report "requests") :if (is-not (get item "estimated_usd") None)
                       (get item "estimated_usd"))))
      (.write-text (/ out "report.json") (+ (json.dumps report :indent 2) "\n"))))
  report)

(defn main []
  (setv cli (argparse.ArgumentParser :description "Develop one testable milestone from a pinned Git tree.")
        mode (.add-mutually-exclusive-group cli :required True)
        goals (.add-mutually-exclusive-group cli))
  (.add-argument cli "--root" :type Path :default project-root)
  (.add-argument cli "--ref" :default "HEAD")
  (.add-argument cli "--doc" :action "append")
  (.add-argument goals "--goal" :default default-goal)
  (.add-argument goals "--after" :type Path :help "previous report whose patch is already in --ref")
  (.add-argument cli "--out" :required True :type Path :help "new directory for the report and accepted patch")
  (.add-argument cli "--branch" :help "also publish the tested patch to a local review branch")
  (.add-argument mode "--fixture" :action "store_true")
  (.add-argument mode "--key-file" :type Path)
  (setv args (.parse-args cli))
  (if args.fixture
      (do (import project_fixture [fixture]) (setv invoke fixture))
      (setv invoke (sol-client (.strip (.read-text args.key_file)) :prompt_limit 98304 :output_limit 4096)))
  (setv report (experiment args.root args.ref args.doc args.goal invoke args.out args.after args.branch))
  (print (get report "status") (+ "— " (or (.get report "error") (.get (.get report "milestone" {}) "claim") "")))
  (print (/ (.resolve args.out) "report.json"))
  (when (or (in "error" report) (!= (get report "status") "passed")) (raise (SystemExit 1))))

(when (= __name__ "__main__") (main))
