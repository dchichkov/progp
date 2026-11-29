(import sysconfig)
(import json os sqlite3 subprocess sys threading unittest)
(import contextlib [closing])
(import contextvars [ContextVar])
(import pathlib [Path])
(import tempfile [TemporaryDirectory])
(import types [SimpleNamespace])
(import unittest.mock [Mock patch])
(import agent_forms [source-of])
(import git_publish [git])
(import prog_eval [read-prog])
(import prog_search [best])
(import prog_store [Space])
(import project_agent [experiment])
(import project_ci [runner])
(import project_fixture [replay])

(setv choose '(defprog choose [repo worker goal]
  (best (pmap (fn [p] (worker p goal)) (fork repo 2))
        (fn [p] (if (satisfies? p goal) 1 None)))))

(defn check [path modules]
  (setv log "")
  (try
    (setv proc (subprocess.run [(str (/ (Path (sysconfig.get-path "scripts")) "python3")) "-B" "-m" "hy" "-c" runner #* modules]
                :cwd path :capture_output True :text True :timeout 45)
          log proc.stderr
          line (get (.splitlines proc.stdout) -1)
          prefix "ARTICODER-RESULT ")
    (when (.startswith line prefix)
      (setv result (json.loads (cut line (len prefix) None)))
      (return {"passed" (and (get result "passed") (= proc.returncode 0))
               "failed" (get result "failed") "tests" (get result "tests") "log" log}))
    (except [error [OSError subprocess.SubprocessError]] (setv log (str error)))
    (except [[IndexError KeyError TypeError ValueError]] None))
  {"passed" False "failed" 1 "tests" 0 "log" log})

(defclass CrossBackendBranchSearch [unittest.TestCase]
  (defn [classmethod] setUpClass [cls]
    (setv scratch (TemporaryDirectory))
    (.addClassCleanup cls scratch.cleanup)
    (setv root (/ (Path scratch.name) "git") out (/ (Path scratch.name) "result")
          cls.root root cls.out out cls.forks [])
    (.mkdir root)
    (git root "init" "-q" "-b" "main")
    (git root "config" "user.name" "Test")
    (git root "config" "user.email" "test@progp.test")
    (for [[name text] (.items {"README.md" "Return two." "value.hy" "(setv value 1)"
                               "test_base.hy" "(import unittest value) (defclass Base [unittest.TestCase] (defn test [self] (.assertIn self value.value [1 2])))"})]
      (.write-text (/ root name) text))
    (git root "add" ".")
    (git root "commit" "-qm" "Seed")
    (setv cls.base (git root "rev-parse" "HEAD")
          plan `(run-plan ~choose coder (goal "Return two." "test_two"))
          fix (replay '(milestone "Return two." ["value.hy"] "Done.")
            '(acceptance "test_two.hy" "(import unittest value) (defclass Two [unittest.TestCase] (defn test [self] (.assertEqual self value.value 2)))")
            '(edits (replace "value.hy" "value 1" "value 2")) '(review "Passed." 8))
          pin (SimpleNamespace :id "pinned-witness" :source
                "(defprog witness [prior] (retry (fn [] (check! (request!)))))")
          init Space.__init__)
    (defn observe-space [space db caps]
      (when (and (in "fork" caps) (in "satisfies?" caps))
        (setv real-fork (get caps "fork") cls.row-factory db.row_factory)
        (defn observe-fork [#* args]
          (setv children (real-fork #* args))
          (.extend cls.forks (lfor child children (get child :snapshot :root)))
          children)
        (setv caps {#** caps "fork" observe-fork}))
      (init space db caps))
    (defn invoke [policy prompt]
      (if (and (in "Return (milestone" prompt) (in "Submit the parallel plan" prompt))
        {"fixture" True "source" (source-of plan)}
        (fix policy prompt)))
    (with [_ (patch.dict os.environ {"XDG_STATE_HOME" scratch.name})
           _ (patch.object Space "__init__" observe-space)
           _ (patch "project_agent.check_project" :side_effect check)]
      (setv cls.result (experiment root "HEAD" None "Submit the parallel plan" invoke out
                                  :branch "candidate" :witness-route (Mock :side_effect [pin])))))

  (defn test_git_publishes_first_passing_fork [self]
    (.assertEqual self (.get self.result "status") "passed" (.get self.result "error"))
    (.assertEqual self (len self.forks) 2)
    (.assertNotEqual self (get self.forks 0) (get self.forks 1))
    (.assertEqual self (lfor child (get self.result "children") (get child "status"))
                  ["passed" "passed"])
    (for [child (get self.result "children")]
      (setv report (json.loads (.read-text (Path (get child "report")))))
      (.assertEqual self (get report "test") "test_two.hy")
      (.assertIs self (get report "attempts" -1 "acceptance" "passed") True))
    (for [path self.forks]
      (.assertEqual self (git path "show" "HEAD:value.hy") "(setv value 2)")
      (setv checked (check path ["test_two"]))
      (.assertIs self (get checked "passed") True (get checked "log"))
      (.assertEqual self (get checked "tests") 1))
    (.assertEqual self (Path (get self.result "returned_repository" "root")) (get self.forks 0))
    (.assertEqual self (git self.root "show" "candidate:value.hy") "(setv value 2)")
    (.assertEqual self (git self.root "rev-parse" "refs/heads/main") self.base))

  (defn test_stored_pmap_keeps_order_on_owner_with_private_contexts [self]
    ;; Reopen the initialized SQLite store from the submitted-plan fixture.
    (setv databases (list (.rglob self.out "plans.sqlite3")))
    (.assertEqual self (len databases) 1)
    (with [db (closing (sqlite3.connect (get databases 0) :isolation_level None))]
      (setv db.row_factory self.row-factory)
      (.execute db "PRAGMA foreign_keys = ON")
      (setv store (Space db {}) ops (.operations store))
      (.assertIn self "pmap" ops "Stored spaces must expose pmap to checked programs")
      (.assertTrue self (callable (get ops "pmap")))
      (setv base (.commit store "(defprog branch-value [] 1)")
            forks [] seen [] revisions {} owner (threading.current-thread)
            context (ContextVar "branch-search") token (.set context "caller"))
      (defn fork [rev n]
        (setv values ((get ops "fork") rev n))
        (.extend forks values)
        values)
      (defn passes [rev] (in (rev) [2 3]))
      (defn worker [branch goal]
        (setv value (if (is branch (get forks 0)) 2 3) before (.get context))
        (.set context value)
        (.append seen #(branch before (.get context) (threading.current-thread)))
        (setv revision (.edit store branch [] branch.form
                              (read-prog f"(defprog branch-value [] {value})"))
              (get revisions value) revision)
        revision)
      (setv planner (Space db {#** ops "fork" fork "best" best
                              "satisfies?" (fn [rev goal] (goal rev))})
            search (.commit planner choose))
      (try
        (setv winner (search base worker passes))
        (.assertEqual self (.get context) "caller")
        (finally (.reset context token)))
      (.assertEqual self (len forks) 2)
      (.assertEqual self (len seen) 2)
      (.assertIs self (get seen 0 0) (get forks 0))
      (.assertIs self (get seen 1 0) (get forks 1))
      (.assertEqual self (lfor item seen (cut item 1 None))
                    [#("caller" 2 owner) #("caller" 3 owner)])
      (setv first (get revisions 2) second (get revisions 3))
      (.assertTrue self (and (passes first) (passes second)))
      (.assertEqual self [(first) (second)] [2 3])
      (.assertNotEqual self first.id second.id)
      (.assertIs self winner first)
      (setv original (.load store base.id))
      (.assertEqual self [(base) (original)] [1 1])
      (.assertEqual self original.source base.source))))
