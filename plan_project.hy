"Give a stored Articoder plan a pinned Git source and a directory for its standalone forks."
(import shutil subprocess)
(import contextlib [closing])
(import copy [deepcopy])
(import pathlib [Path])
(import tempfile [mkdtemp])
(import threading [Lock RLock])
(import git_publish [git candidate-tree signed-commit])
(import repo_files [snapshot])
(import plan_submission [reserve])
(import work [budget-summary cost-summary document documents])
(import list_forms [render-edit])
(import identity [current fresh-address principal])

(defn project-goal [contract check]
  "check receives the candidate revision, including its pinned :snapshot."
  {:contract contract :examples [contract] :check check})

(defn project-repository [root ref output invoke [backend None] * [options None] [children None] [actor None] [report None] [checkpoint None] [register None]]
  (setv output (.resolve (Path output)) pinned (snapshot root ref) settings (dict (or options {}))
        docs (.pop settings "docs" None))
  (setv actor (or actor (.get current) (principal None (or backend "injected")))
        receipt-lock (Lock))
  (defn project [tree owned]
    (setv initial {:source (get tree :commit) :snapshot tree}
          repo {#** (if owned {:write-work write-work :work-lock (RLock)} {}) #** (if (is report None) {} {:report report})
                :principal (if owned (actor._replace :address (fresh-address)) actor) :snapshot tree :history [initial] :failures None :base-index 0 :label "project "
                :step (fn [] (reserve "steps")) :fork fork :judge judge :edit (if owned edit read-only)})
    (when (and owned (is-not register None)) (register repo))
    repo)
  (defn judge [revision goal]
    (when (not (and (isinstance goal dict) (callable (.get goal ':check))))
      (raise (ValueError "Expected a bound project goal.")))
    (if ((get goal :check) revision) [] [(get goal :contract)]))
  (defn read-only [#* args]
    (raise (ValueError "Fork the source project before revising it.")))
  (defn fork [repo]
    (reserve "forks")
    (.mkdir output :parents True :exist-ok True)
    (setv parent (get repo :snapshot) base (get parent :commit)
          child (Path (mkdtemp :dir output :prefix "fork-")))
    (try
      (git child "init" "--quiet")
      (git child "fetch" "--quiet" "--no-tags" (str (get parent :root)) base)
      (git child "checkout" "--quiet" "-b" "experiment" base)
      (project (snapshot child) True)
      (except [Exception] (shutil.rmtree child) (raise))))
  (defn write-work [repo expected doc kind indices value]
    (with [(get repo :work-lock)]
      (when (is-not expected (get repo :snapshot)) (raise (ValueError "The work revision changed during the edit.")))
      (setv snapshot-before (get repo :snapshot) child (get snapshot-before :root) base (get snapshot-before :commit)
            path (get documents doc) entry (git child "ls-tree" base "--" path))
      (when (or (!= base (git child "rev-parse" "HEAD")) (git child "status" "--porcelain")
                (and entry (not (in path (get snapshot-before :entries))))
                (and (not entry) (or (.exists (/ child path)) (.is-symlink (/ child path)))))
        (raise (ValueError "The work document requires a clean fork at its pinned revision and a regular file.")))
      (setv old (or (document repo path) "") [text result] (render-edit doc old kind indices value))
      (when (!= old text)
        (setv tree (candidate-tree child base text path (if entry (get (.split entry) 0) "100644"))
              who (or (.get current) (get repo :principal))
              commit (signed-commit child base tree (+ "Edit " path) who.address)
              candidate (snapshot child commit))
        (git child "merge" "--ff-only" "--no-overwrite-ignore" commit)
        (setv (get repo :snapshot) candidate (get repo :failures) None)
        (.append (get repo :history) {:source commit :snapshot candidate :work-edit path}))
      result))

  (defn edit [repo goal evidence]
    (with [(get repo :work-lock)]
      (edit-project repo goal evidence)))

  (defn edit-project [repo goal evidence]
    (import project_agent [experiment])
    (reserve "milestones")
    (setv tree (get repo :snapshot) child (get tree :root) base (get tree :commit))
    (when (or (!= base (git child "rev-parse" "HEAD")) (git child "status" "--porcelain"))
      (raise (ValueError "The standalone checkout changed since this plan read it.")))
    (setv folder (Path (mkdtemp :dir output :prefix "milestone-"))
          run-path (/ folder "run")
          receipt {"report" (str (/ run-path "report.json")) "status" "running" "goal" (get goal :contract)})
    (defn record [changes]
      (with [receipt-lock]
        (.update receipt changes)
        (when (and (is-not children None) (is-not checkpoint None)) (checkpoint))))
    (defn progress [state]
      (record (dfor key ["step" "status" "identity" "estimated_usd" "cost"]
                    :if (in key state) key (get state key))))
    (when (is-not children None)
      (with [receipt-lock]
        (.append children receipt)
        (when (is-not checkpoint None) (checkpoint))))
    (setv child-report (try
      (experiment child base docs (+ (get goal :contract) "\n" evidence) invoke run-path
                  :branch (+ "plans/" folder.name) :backend backend :actor (.get current)
                  :progress-observer (when (is-not children None) progress) #** settings)
      (except [Exception]
        (record {"status" "failed"})
        (raise))))
    (record {"status" (get child-report "status")
             "estimated_usd" (.get child-report "estimated_usd" (.get receipt "estimated_usd"))
             "cost" (cost-summary {:report child-report})})
    (when (!= (get child-report "status") "passed")
      (raise (ValueError f"{folder}: {(get child-report "error")}")))
    (setv commit (get child-report "commit") candidate (snapshot child commit))
    (when (or (!= base (git child "rev-parse" "HEAD")) (git child "status" "--porcelain"))
      (raise (ValueError "The standalone checkout changed during CI.")))
    (git child "merge" "--ff-only" commit)
    (setv (get repo :snapshot) candidate)
    {:source commit :snapshot candidate :report (/ folder "run" "report.json")})
  (project pinned False))

(defn execute-plan [run form modules]
  (import project_agent [check-project notify-progress run-check save-report test-modules])
  (import plan_submission [plan-scope project-caps search-forks tagged validate-plan])
  (import agent_forms [Agent commit-agent! load-agent source-of])
  (import prog_store [Space])
  (import releases [open-store])
  (import coder [coder])
  (setv form (validate-plan form)
        report (get run :report) base (get report "base") checkout (get run :checkout)
        out (get run :out) invoke (get run :invoke)
        bindings [] results {} check-locks {} worker-revisions {} names []
        repositories {} project-lock (Lock) result-lock (Lock)
        planner (get form 1)
        (get report "worker_revisions") worker-revisions
        (get report "worker_identities") {}
        (get report "plan") (source-of form)
        (get report "milestone") {"claim" (get report "goal") "files" []})
  (defn checkpoint []
    (save-report out report)
    (notify-progress (.get run ':progress-observer) (deepcopy report)))

  (defn register [repo]
    (with [project-lock] (setv (get repositories (id repo)) repo)))

  (defn require-project [repo]
    (with [project-lock]
      (when (or (not (isinstance repo dict)) (is-not (.get repositories (id repo)) repo))
        (raise (ValueError "Expected a repository bound to this project plan."))))
    repo)

  (defn commit-definition! [db definition]
    (setv source (source-of definition))
    (if (tagged definition 'defprog)
      (. (.commit space definition) id)
      (commit-agent! db source)))

  (defn load-definition [db ident definition [address None]]
    (when (not (tagged definition 'defprog))
      (return (load-agent db ident address)))
    (setv evaluate (.load space ident) stored evaluate.form)
    (defn evaluate-project [repo #* args]
      (require-project (evaluate (require-project repo) #* args)))
    (Agent stored evaluate-project (or address (fresh-address))))
  (defn acceptance [rev module]
    (setv tree (get rev :snapshot) ident (get tree :commit) path (get tree :root) key #(ident module))
    (with [result-lock] (setv check-lock (.setdefault check-locks key (Lock))))
    (with [check-lock]
      (when (not (in key results))
        (setv present (any (gfor ext [".hy" ".py"] (in (+ module ext) (get tree :entries)))))
        (when present
          (when (or (!= ident (git path "rev-parse" "HEAD")) (git path "status" "--porcelain"))
            (raise (ValueError "The candidate checkout differs from its pinned revision."))))
        (setv (get results key) (and present (get (check-project path [module]) "passed"))))
      (get results key)))

  (with [_ (plan-scope (if (tagged planner 'defprog) (+ 1 search-forks) 8)) db (closing (open-store (str (/ out "plans.sqlite3"))))]
    (setv space (Space db (project-caps require-project))
          ident (commit-definition! db planner)
          (get report "plan_revision") ident
          parent (project-repository checkout base (/ out "children") invoke.invoke invoke.backend
                 :actor (get run :principal) :report report
                 :children (.setdefault report "children" []) :checkpoint checkpoint :register register
                 :options {"confirm_tokens" (get run :confirm-tokens) "context_tokens" (get run :context-tokens)
                           "docs" (get report "documents")
                           "witness_route" (.get run ':witness-route) "witness" (.get run ':witness)}))
    (for [[param arg] (zip (cut (get form 1 2) 1 None) (cut form 2 None) :strict True)]
      (if (tagged arg 'goal)
        (do (setv contract (str (get arg 1)) module (str (get arg 2)))
            (when (in module modules) (raise (ValueError f"Choose a new acceptance module; {module} already exists.")))
            (.append names module)
            (defn check [rev [test module]] (acceptance rev test))
            (.append bindings (project-goal (+ contract f" Write the acceptance test in {module}.hy.") check)))
        (do (setv definition (if (= arg 'coder) coder.agent-form arg)
                  worker (commit-definition! db definition)
                  (get worker-revisions (str param)) worker)
            (setv instance (load-definition db worker definition)
                  (get report "worker_identities" (str param)) instance.address)
            (.append bindings instance))))
    (setv repo ((get parent :fork) parent)
          result (try ((load-definition db ident planner (get report "identity")) repo #* bindings)
                      (finally (setv (get report "budget") (budget-summary run)))))
    (require-project result)
    (setv tree (get result :snapshot) child (get tree :root) tip (get tree :commit)
          (get report "returned_repository") {"root" (str child) "commit" tip})
    (git child "merge-base" "--is-ancestor" base tip)
    (git checkout "fetch" "--quiet" "--no-tags" (str child) tip)
    (git checkout "checkout" "--quiet" "--detach" tip)
    (when (not (<= (set names) (set (test-modules (get tree :entries)))))
      (raise (ValueError "Returned revision is missing a declared acceptance module.")))
    (setv checks (dfor name names name (run-check run "acceptance-ci" [name]))
          target {"passed" (all (gfor result (.values checks) (get result "passed")))
                  "tests" (sum (gfor result (.values checks) (get result "tests"))) "modules" checks}
          regression (run-check run "regression-ci" modules)
          (get report "attempts") [{"acceptance" target "regressions" regression}])
    (when (not (and (get target "passed") (get regression "passed")
                    (= (get regression "tests") (get report "baseline" "tests"))))
      (raise (ValueError "Returned revision failed acceptance or regression CI.")))
    (setv patch (.decode (subprocess.check-output
                 ["git" "-C" (str checkout) "diff" "--no-ext-diff" "--no-textconv" "--binary" base tip])))
    (setv (get report "changed_paths") (.splitlines (git checkout "diff" "--name-only" base tip))
          (get report "milestone" "files") (get report "changed_paths"))
    patch))
