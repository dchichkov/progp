(import hy unittest)
(import contextlib [closing])
(import pathlib [Path])
(import tempfile [TemporaryDirectory])
(import unittest.mock [patch])
(import agent_forms [commit-agent! load-agent source-of])
(import coder [coder])
(import evolve_coder [repair-loop])
(import git_publish [git])
(import mail_store [open-mail read-since send!])
(import plan_project [project-goal project-repository])
(import programs [repository interpret satisfies?])
(import project_fixture [replay])
(import releases [open-store])
(import repo_files [read-file])
(import review_board [board])

(defn example [db name]
  (load-agent db (commit-agent! db (.read-text (.with-name (Path __file__) (+ name ".arti"))))))

(defn board-check [revision goal]
  (setv failures [])
  (for [[[member writable off] expected] (get goal :examples)]
    (with [db (closing (open-mail ":memory:" "board-fix"))]
      (for [actor (if member ["reader" "writer"] ["reader"])]
        (.execute db "INSERT INTO members VALUES (?,?)" [(source-of board) actor]))
      (setv allow (interpret (get revision :form) (dict (zip (get goal :params) [member writable off]))))
      (when (and allow member) (send! db "post" "writer" board '(post "hello")))
      (setv [posts _] (read-since db "reader" board 0)
            private (.fetchone (.execute db "SELECT count(*) FROM messages WHERE destination<>?" [(source-of board)])))
      (when (or (!= allow expected) (!= (len posts) expected) (!= private #(0))
                (and expected (!= (get (hy.read (get posts 0)) -1) '(post "hello"))))
        (.append failures (get goal :contract)))))
  failures)

(defclass Delegation [unittest.TestCase]
  (defn test-board-supervisor-repairs-a-regression [self]
    (setv params '[member writable off]
          publish {:params params :contract "Publish and read back on the topic." :examples [[[1 1 0] 1]] :initial 'off}
          access {:params params :contract "Deny a read-only caller or nonmember." :examples [[[1 0 0] 0] [[0 1 0] 0]]}
          replies (iter ["member" "off" "(min member writable)"]) prompts [])
    (defn propose [prompt] (.append prompts prompt) (next replies))
    (setv repo (repository propose publish) (get repo :judge) board-check)
    (with [db (closing (open-store ":memory:"))]
      (setv supervisor (example db "board-fix")
            writer (load-agent db (commit-agent! db (repair-loop '(examples goal))))
            reviewer (load-agent db (commit-agent! db (repair-loop '(first-failure repo)))))
      (.assertIs self repo (supervisor repo writer reviewer publish access))
      (.assertTrue self (satisfies? repo [publish access]))
      (.assertEqual self (len prompts) 3)
      (.assertIn self "[[[1, 1, 0], 1]]" (get prompts 0))
      (.assertIn self (get access :contract) (get (.splitlines (get prompts 1)) -1))
      (.assertIn self "[[[1, 1, 0], 1]]" (get prompts 2))
      (with [(.assertRaisesRegex self ValueError "Articoder agent")]
        (supervisor (| repo {:history [(get repo :history 0)]}) print reviewer publish access))))

  (defn test-higher-order-cycle [self]
    (with [db (closing (open-store ":memory:"))]
      (setv delegate (load-agent db (commit-agent! db "(defagent relay [repo peer goal] (peer repo peer goal))"))
            repo {:history [{:source "base"}]})
      (with [(.assertRaisesRegex self ValueError "same revision")]
        (delegate repo delegate "goal"))
      (.assertEqual self (len (get repo :history)) 1)))

  (defn test-standalone-fork [self]
    ;; Observe these two tiny acceptance cases directly when running inside project CI.
    ;; The same scenario can also run with the native project CI runner.
    (defn check [root modules]
      (setv passed (all (gfor name modules
        (cond (= name "test_conversion") (.is-file (/ root "coder.arti"))
              (= name "test_trial") (= (.read-text (/ root "value.hy")) "(setv value 2)")
              True True))))
      {"passed" passed "failed" (not passed) "tests" (len modules) "log" "fixture CI"})
    (with [_ (patch "project_agent.check_project" :side_effect check) tmp (TemporaryDirectory)]
      (self.run-fork tmp))
    None)

  (defn run-fork [self tmp]
    (with [db (closing (open-store ":memory:"))]
      (setv root (/ (Path tmp) "source") output (/ (Path tmp) "experiments"))
      (.mkdir root)
      (git root "init" "-b" "main")
      (git root "config" "user.name" "Test") (git root "config" "user.email" "test@progp.test")
      (for [[name source] (.items {"README.md" "A standalone experiment." "value.hy" "(setv value 1)"
                                  "test_base.hy" "(import unittest) (defclass Base [unittest.TestCase] (defn test-base [self] (.assertTrue self True)))"})]
        (.write-text (/ root name) source))
      (git root "add" ".") (git root "commit" "-m" "Baseline")
      (setv base (git root "rev-parse" "HEAD")
            worker (repair-loop '(examples goal))
            setup (project-goal "Install the standalone coder." (fn [rev] (in "coder.arti" (get rev :snapshot :entries))))
            goal (project-goal "Try returning two." (fn [rev] (= (read-file rev "value.hy") "(setv value 2)")))
            conversion (replay '(milestone "Install a coder." ["value.hy"] "Run it.")
              '(acceptance "test_conversion.hy" "(import unittest) (import pathlib [Path]) (defclass C [unittest.TestCase] (defn test-worker [self] (.assertTrue self (.is-file (Path \"coder.arti\")))))")
              `(edits (create "coder.arti" ~worker)) '(review "Installed." 8))
            trial (replay '(milestone "Try returning two." ["value.hy"] "Review it.")
              '(acceptance "test_trial.hy" "(import unittest value) (defclass C [unittest.TestCase] (defn test-value [self] (.assertEqual self value.value 2)))")
              '(edits (replace "value.hy" "value 1" "value 2")) '(review "Passed." 8))
            stages [])
      (defn invoke [policy prompt]
        (when (.startswith (get (.splitlines prompt) 1) "Return (milestone") (.append stages prompt))
        ((if (= (len stages) 1) conversion trial) policy prompt))
      (setv source (project-repository root base output invoke "fixture")
            experiment (example db "fork-experiment"))
      (.write-text (/ root "value.hy") "uncommitted parent edit")
      (setv result (experiment source coder setup goal) child (get result :snapshot :root))
      (.assertEqual self (len stages) 2)
      (.assertIn self "['Try returning two.']" (get stages 1))
      (.assertEqual self (git child "rev-parse" "HEAD~2") base)
      (.assertEqual self (git child "rev-parse" "HEAD") (get result :snapshot :commit))
      (.assertEqual self (git child "branch" "--show-current") "experiment")
      (.assertEqual self (git child "remote") "")
      (.assertEqual self (read-file result "coder.arti") worker)
      (.assertEqual self (read-file result "value.hy") "(setv value 2)")
      (.assertEqual self (git root "rev-parse" "HEAD") base)
      (.assertEqual self (.read-text (/ root "value.hy")) "uncommitted parent edit")
      (.assertFalse self (.exists (/ root "coder.arti")))
      (.assertEqual self (len (get source :history)) 1)
      result)))

(when (= __name__ "__main__") (unittest.main))
