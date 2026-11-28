"Give a stored Articoder plan a pinned Git source and a directory for its standalone forks."
(import shutil)
(import pathlib [Path])
(import tempfile [mkdtemp])
(import git_publish [git])
(import repo_files [snapshot])
(import project_agent [experiment])

(defn project-goal [contract check]
  "check receives the candidate revision, including its pinned :snapshot."
  {:contract contract :examples [contract] :check check})

(defn project-repository [root ref output invoke [backend None]]
  (setv output (.resolve (Path output)) pinned (snapshot root ref))
  (defn project [tree owned]
    (setv initial {:source (get tree :commit) :snapshot tree})
    {:snapshot tree :history [initial] :failures None :base-index 0 :label "project "
     :fork fork :judge judge :edit (if owned edit read-only)})
  (defn judge [revision goal]
    (if ((get goal :check) revision) [] [(get goal :contract)]))
  (defn read-only [#* args]
    (raise (ValueError "Fork the source project before revising it.")))
  (defn fork [repo]
    (.mkdir output :parents True :exist-ok True)
    (setv parent (get repo :snapshot) base (get parent :commit)
          child (Path (mkdtemp :dir output :prefix "fork-")))
    (try
      (git child "init" "--quiet")
      (git child "config" "user.name" "Articoder")
      (git child "config" "user.email" "coder@progp.test")
      (git child "fetch" "--quiet" "--no-tags" (str (get parent :root)) base)
      (git child "checkout" "--quiet" "-b" "experiment" base)
      (project (snapshot child) True)
      (except [Exception] (shutil.rmtree child) (raise))))
  (defn edit [repo goal evidence]
    (setv tree (get repo :snapshot) child (get tree :root) base (get tree :commit))
    (when (or (!= base (git child "rev-parse" "HEAD")) (git child "status" "--porcelain"))
      (raise (ValueError "The standalone checkout changed since this plan read it.")))
    (setv folder (Path (mkdtemp :dir output :prefix "milestone-"))
          report (experiment child base None (+ (get goal :contract) "\n" evidence) invoke (/ folder "run")
                             :branch (+ "plans/" folder.name) :backend backend))
    (when (!= (get report "status") "passed")
      (raise (ValueError f"{folder}: {(get report "error")}")))
    (setv commit (get report "commit") candidate (snapshot child commit))
    (when (or (!= base (git child "rev-parse" "HEAD")) (git child "status" "--porcelain"))
      (raise (ValueError "The standalone checkout changed during CI.")))
    (git child "merge" "--ff-only" commit)
    (setv (get repo :snapshot) candidate)
    {:source commit :snapshot candidate :report (/ folder "run" "report.json")})
  (project pinned False))
