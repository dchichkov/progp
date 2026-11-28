(require coder [defagent])
(import argparse hashlib json os subprocess time)
(import contextlib [closing nullcontext])
(import hy.models [Expression Integer])
(import pathlib [Path])
(import tempfile [TemporaryDirectory])
(import git_publish [git publish-branch])
(import inference [meter standard])
(import project_ci [check-project])
(import project_forms [acceptance context-paths edits literal milestone parts read-response])
(import repo_files [project-root read-file snapshot staged-paths])
(import runtime [backend-options live-client])
(import audit [Journal disposition model-call now recent-project-activity])

(setv policy (dict standard :cache_key "articoder-project-v1")
      default-goal "Choose one small, missing, testable capability from the project documents."
      syntax "Return one bare Lisp form. Use double-quoted strings, escaping embedded quotes and newlines.")

(defn ask [run stage contract context]
  (setv documents (.get context "documents" {})
        sources (.get context "sources")
        payload context)
  (when (and documents sources)
    (setv payload (| context {"sources"
      (dfor [path text] (.items sources) path
        (if (and (in path documents) (= text (get documents path)))
            {"same_as_document" path}
            text))})))
  (setv prompt (.join "\n" [syntax contract (json.dumps payload :ensure_ascii False)])
        start (time.monotonic))
  (when (> (len (.encode prompt)) 98304) (raise (ValueError "Selected context exceeds 96 KiB.")))
  (setv invoke (get run :invoke)
        reply (try (model-call invoke policy prompt "project-coder" stage)
                   (except [error RuntimeError]
                     (| {"error" (str error)} (if (hasattr error "activity_id") {"activity_id" error.activity_id} {}))))
        cost (meter reply policy)
        receipt (| reply {"stage" stage "seconds" (- (time.monotonic) start) "estimated_usd" cost}))
  (.append (get run :report "requests") receipt)
  (when (in "error" reply) (raise (RuntimeError (get reply "error"))))
  (when (and (is cost None) (not (.get reply "subscription")))
    (disposition invoke reply "rejected" "Missing inference price or usage.")
    (raise (RuntimeError "Missing inference price or usage.")))
  (try (setv form (read-response (get reply "source")))
       (except [error ValueError] (disposition invoke reply "rejected" (str error)) (raise)))
  (disposition invoke reply "parsed")
  form)

(defn run-check [run stage modules]
  (setv invoke (get run :invoke))
  (when (isinstance invoke Journal)
    (with [db (closing (.connect invoke))]
      (.execute db "CREATE TABLE IF NOT EXISTS project_checks(started_at TEXT NOT NULL, stage TEXT NOT NULL)")
      (.execute db "INSERT INTO project_checks VALUES (?,?)" [(now) stage])))
  (check-project (get run :checkout) modules))

(defn attempt! [run context name modules]
  (setv root (get run :checkout) selected (get context "sources")
        report (get run :report) attempts (get report "attempts")
        proposal (ask run "edit"
          "Return (edits (replace \"selected/path.hy\" \"unique exact old text\" \"new text\") (create \"new.hy\" \"full text\" ) ...). Use only the edits needed. Existing tests and the acceptance test are frozen. Each attempt starts from the supplied sources."
          (| context {"previous_attempts" attempts}))
        changes (edits proposal root selected name)
        attempt {"files" (list changes) "edits" (get report "requests" -1 "source")})
  (.append attempts attempt)
  (for [[path value] (.items changes)] (.write-bytes (/ root path) (.encode value)))
  (setv target (run-check run "acceptance-ci" [(. (Path name) stem)]) (get attempt "acceptance") target)
  (when (and (get target "passed") (= (get target "tests") (get report "red" "tests")))
    (setv regression (run-check run "regression-ci" modules) (get attempt "regressions") regression)
    (when (and (get regression "passed") (= (get regression "tests") (get report "baseline" "tests")))
      (return (list changes))))
  (for [path changes]
    (if (in path selected)
        (.write-bytes (/ root path) (.encode (get selected path)))
        (.unlink (/ root path))))
  None)

(defn choose-milestone [run intent files]
  (setv contract "Return (milestone \"one observable capability with acceptance criterion\" [\"file.hy\" ...] \"next goal\"). Select up to six tracked files, including the implementations of interfaces the acceptance test will call."
        context (| intent {"tracked_files" files})
        form (ask run "plan" (+ contract " Before deciding, you may make one optional inspection: return (inspect [\"path.hy\" ...]) for source or (inspect-activity) for recent project-coder activity.") context))
  (cond
    (and (isinstance form Expression) form (= (get form 0) 'inspect))
    (setv [selection] (parts form 'inspect 1)
          paths (context-paths selection files)
          (get run :report "inspected") paths
          form (ask run "plan" contract (| context {"sources" (dfor p paths p (read-file run p))})))

    (and (isinstance form Expression) form (= (get form 0) 'inspect-activity))
    (do
      (parts form 'inspect-activity 0)
      (setv form (ask run "plan" contract
                    (| context {"activity" (recent-project-activity (get run :invoke))})))))
  (milestone form files))

(defn prove-gap! [run context]
  (setv root (get run :checkout) report (get run :report) feedback {})
  (for [_ (range 2)]
    (try
      (setv [name source] (acceptance (ask run "test"
        "Return (acceptance \"test_feature_name.hy\" \"Hy unittest source\"). Exercise the milestone using real project values. Demonstrate the gap with a failing unittest assertion. Assert that a new interface exists before using it. Unhandled exceptions are test errors. Use the supplied interfaces and keep the test focused on the requested behavior. No mocks of that behavior, skips or expected failures."
        (| context feedback)) root))
      (except [error ValueError]
        (setv feedback {"test_error" (str error)}) (continue)))
    (.write-bytes (/ root name) (.encode source))
    (setv red (run-check run "reproduce" [(. (Path name) stem)]) (get report "red") red (get report "test") name)
    (when (get red "failed")
      (return [name (| context {"acceptance" source "failure" (get red "log")})]))
    (.unlink (/ root name))
    (setv feedback {"previous_test" source "test_error" (get red "log")})
    (.append (.setdefault report "rejected_tests" []) feedback))
  (raise (ValueError "Could not demonstrate the missing behavior in two acceptance-test attempts.")))

(defn baseline! [run files]
  (setv modules (lfor path files :if (and (not (in "/" path)) (.startswith path "test_")
                                          (in (. (Path path) suffix) [".hy" ".py"])) (. (Path path) stem)))
  (when (not modules) (raise (ValueError "No existing top-level unittest modules in this project.")))
  (setv baseline (run-check run "baseline-ci" modules) (get run :report "baseline") baseline)
  (when (not (get baseline "passed")) (raise (ValueError "Existing regressions fail on the base commit.")))
  modules)

(defn verified-patch! [run context name modules]
  (setv report (get run :report) root (get run :checkout))
  (for [_ (range 2)]
    (try (setv changed (attempt! run context name modules))
         (except [error ValueError]
           (.append (get report "attempts") {"rejected" (str error)}) (continue)))
    (when changed
      (git root "add" "--" name #* changed)
      (setv (get report "changed_paths") (staged-paths root (get report "base")))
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

(defn experiment [root ref docs goal invoke out [after None] [branch None] [backend None] [keep-checkout False]]
  (.mkdir out :parents True :exist_ok False)
  (setv report {"goal" goal "policy" policy
                "requests" [] "attempts" [] "status" "failed"})
  (when backend (setv (get report "backend") backend))
  (try
    (setv prior (if after (json.loads (.read-text after)) {}))
    (when after
      (setv previous-patch (.decode (.read-bytes (/ after.parent "change.patch"))))
      (when (or (!= (.get prior "status") "passed") (in "error" prior)
                (!= (digest previous-patch) (.get prior "patch_sha256")))
        (raise (ValueError "Previous report requires a successful run and its verified patch."))))
    (setv tree (snapshot root (or ref (.get prior "commit") "HEAD")) base (get tree :commit)
          (get report "base") base
          (get report "documents") (if (is docs None)
            (lfor path ["README.md" "GUIDELINES.md"] :if (in path (get tree :entries)) path) docs))
    (when (not (get report "documents")) (raise (ValueError "Specify a tracked project document with --doc.")))
    (with [folder (if keep-checkout (nullcontext out) (TemporaryDirectory))]
      (setv checkout (/ (.resolve (Path folder)) "checkout"))
      (.mkdir checkout)
      (git checkout "init" "--quiet")
      (git checkout "fetch" "--quiet" "--no-tags" (str (get tree :root)) base)
      (git checkout "checkout" "--quiet" "--detach" base)
      (when after
        (git checkout "merge-base" "--is-ancestor" (get prior "base") base)
        (git checkout "apply" "--reverse" "--check" "-" :data previous-patch)
        (setv goal (get prior "milestone" "next_goal") (get report "goal") goal
              (get report "previous_patch") (get prior "patch_sha256")))
      (setv audited (Journal invoke (/ out "activity.sqlite3") (or backend "injected"))
            patch (project-coder {:snapshot tree :checkout checkout :invoke audited :report report} goal))
      (.write-bytes (/ out "change.patch") (.encode patch))
      (setv (get report "patch_sha256") (digest patch))
      (when branch
        (setv (get report "commit") (publish-patch root base branch patch (get report "milestone" "claim"))
              (get report "branch") branch))
      (setv (get report "status") "passed"))
    (except [error [OSError ValueError KeyError RuntimeError subprocess.SubprocessError]]
      (setv (get report "error") (str error)))
    (finally
      (setv estimates (lfor item (get report "requests") (get item "estimated_usd"))
            (get report "estimated_usd") (when (and (!= backend "subscription") (not (in None estimates)))
                                          (sum estimates)))
      (.write-text (/ out "report.json") (+ (json.dumps report :indent 2) "\n"))))
  report)

(defn main []
  (setv cli (argparse.ArgumentParser :description "Develop one testable milestone from a pinned Git tree.")
        mode (backend-options cli :allow_subscription True)
        goals (.add-mutually-exclusive-group cli))
  (.add-argument cli "--root" :type Path :default project-root)
  (.add-argument cli "--ref" :help "target commit (defaults to the previous published commit or HEAD)")
  (.add-argument cli "--doc" :action "append")
  (.add-argument goals "--goal" :default default-goal)
  (.add-argument goals "--after" :type Path :help "previous report whose patch is already in --ref")
  (.add-argument goals "--review-run" :type Path :metavar "REPORT"
                 :help "run or resume a coder/reviewer exchange for an already verified project report")
  (.add-argument cli "--mail-review" :action "store_true" :help "follow this milestone with a durable coder/reviewer exchange")
  (.add-argument cli "--strict-review-members" :action "store_true" :help "require existing board membership for each owner")
  (.add-argument cli "--review-member" :action "append" :default [] :metavar "ADDRESS"
                 :help "admit an additional agent to the repository review board (repeatable)")
  (.add-argument cli "--out" :required True :type Path
                 :help "new milestone directory, or the mailbox directory to create or resume with --review-run")
  (.add-argument cli "--keep-checkout" :action "store_true" :help "retain the in-progress source under OUT/checkout for review")
  (.add-argument cli "--branch" :help "also publish the tested patch to a local review branch")
  (.add-argument mode "--fixture" :nargs "?" :const "coder" :choices ["coder" "ancestor"]
                 :help "run an offline rehearsal (default: improve the coder)")
  (setv args (.parse-args cli))
  (when (and args.review-member (not (or args.review-run args.mail-review)))
    (.error cli "--review-member requires --mail-review or --review-run."))
  (when (and args.review_run (or args.branch args.ref args.doc))
    (.error cli "--review-run takes its revision and documents from the saved report."))
  (if args.fixture
      (do (import project_fixture [coder-fixture fixture])
          (setv backend "fixture" invoke (if (= args.fixture "ancestor") fixture coder-fixture)))
      (try (setv [backend invoke] (live-client args :prompt_limit 98304 :output_limit 4096))
           (except [error RuntimeError] (.error cli (str error)))))
  (print f"Project harness using {backend}" :flush True)
  (when (not args.review_run)
    (setv report (experiment args.root args.ref args.doc args.goal invoke args.out args.after args.branch backend args.keep-checkout))
    (print (get report "status") (+ "— " (or (.get report "error") (.get (.get report "milestone" {}) "claim") "")))
    (print (/ (.resolve args.out) "report.json"))
    (when (!= (get report "status") "passed") (raise (SystemExit 1))))
  (when (or args.mail_review args.review_run)
    (import sqlite3)
    (import project_review [review-run])
    (when args.fixture (import project_fixture [mail-fixture]) (setv invoke mail-fixture))
    (setv previous (or args.review_run (/ args.out "report.json")))
    (try (review-run args.root previous args.out backend invoke args.review-member args.strict-review-members)
         (except [error [OSError RuntimeError ValueError KeyError sqlite3.Error subprocess.SubprocessError]]
           (.exit cli 1 f"Review failed: {error}\nReport: {previous}\nMailbox directory: {args.out}\n")))
    (print (/ (.resolve args.out) "mail-review.json"))))

(when (= __name__ "__main__") (main))
