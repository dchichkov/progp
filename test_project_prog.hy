(import json os unittest)
(import pathlib [Path])
(import tempfile [TemporaryDirectory])
(import types [SimpleNamespace])
(import unittest.mock [Mock patch])
(import agent_forms [source-of])
(import git_publish [git])
(import prog_library [library])
(import prog_store [Space])
(import project_agent [experiment])
(import project_fixture [check-fixture replay])

(setv branch-search '(defprog choose [repo worker goal]
  (best (pmap (fn [p] (worker p goal)) (fork repo 2))
        (fn [p] (if (satisfies? p goal) 1 None)))))

(defclass ProjectProgram [unittest.TestCase]
  (defn test-uniform-development-and-stable-128-way-search [self]
    (setv develop (library "develop") judge (fn [value] (when (!= value 3) 0)))
    (.assertEqual self (develop 1 judge (fn [v error] (+ v 1)) 2) 3)
    (setv search (library "search" {"fork" (fn [program n] (list (range n)))})
          winner (search None 17 128 (fn [p goal] [p (abs (- p goal))]) (fn [trial] (- (get trial 1)))))
    (.assertEqual self winner [17 0])
    (setv discover (library "discover") scores {"base" 1 "winner" 2}
          [selected search fresh] (discover "base" ["bad" "winner" "winner"]
             (fn [program] (get scores program)) (fn [program] 0)))
    (.assertEqual self selected "base")
    (.assertEqual self (len search) 2)
    (.assertTrue self (get search 0 "error"))
    (.assertEqual self (len fresh) 2)
    (setv [selected search fresh] (discover "base" ["rejected"] (fn [_] None) (fn [_] 0)))
    (.assertEqual self selected "base")
    (.assertIsNone self (get search 0 "result"))
    (.assertEqual self (len fresh) 1))

  (defn test-model-plan-on-two-project-forks [self]
    (with [scratch (TemporaryDirectory) _ (patch.dict os.environ {"XDG_STATE_HOME" scratch})]
      (setv root (/ (Path scratch) "git") out (/ (Path scratch) "result"))
      (.mkdir root)
      (git root "init" "-q" "-b" "main")
      (git root "config" "user.name" "Test")
      (git root "config" "user.email" "test@progp.test")
      (for [[path content] (.items {"README.md" "Return two." "value.hy" "(setv value 1)"
                                    "test_base.hy" "(import unittest value) (defclass Base [unittest.TestCase] (defn test [self] (.assertIn self value.value [1 2])))"})]
        (.write-text (/ root path) content))
      (git root "add" ".") (git root "commit" "-qm" "Seed")
      (setv base (git root "rev-parse" "HEAD")
            plan `(run-plan ~branch-search coder (goal "Return two." "test_two"))
            fix (replay '(milestone "Return two." ["value.hy"] "Done.")
              '(acceptance "test_two.hy" "(import unittest value) (defclass Two [unittest.TestCase] (defn test [self] (.assertEqual self value.value 2)))")
              '(edits (replace "value.hy" "value 1" "value 2")) '(review "Passed." 8))
            pin (SimpleNamespace :id "pinned-witness" :source
                  "(defprog witness [prior] (retry (fn [] (check! (request!)))))")
            route (Mock :side_effect [pin])
            forks [] init Space.__init__)
      (defn observe-space [space db caps]
        (when (and (in "fork" caps) (in "satisfies?" caps))
          (setv real-fork (get caps "fork"))
          (defn observe-fork [repo n]
            (setv children (real-fork repo n))
            (.extend forks (lfor child children (Path (get child :snapshot :root))))
            children)
          (setv caps {#** caps "fork" observe-fork}))
        (init space db caps))
      (defn invoke [policy prompt]
        (if (and (in "Return (milestone" prompt) (in "Submit the parallel plan" prompt))
          {"fixture" True "source" (source-of plan)}
          (fix policy prompt)))
      (with [_ (patch.object Space "__init__" observe-space)
             _ (patch "project_agent.check_project" :side_effect check-fixture)]
        (setv result (experiment root "HEAD" None "Submit the parallel plan" invoke out
                                 :branch "candidate" :witness-route route)))
      (.assert_called_once_with route)
      (.assertEqual self (get result "status") "passed" (.get result "error"))
      (.assertEqual self (len (get result "children")) 2)
      (.assertEqual self (lfor child (get result "children") (get child "status")) ["passed" "passed"])
      (for [child (get result "children")]
        (setv report (json.loads (.read-text (Path (get child "report")))))
        (.assertEqual self (get report "witness_policy") (get result "witness_policy"))
        (.assertEqual self (get report "witness_policy" "revision") pin.id)
        (.assertEqual self (get report "test") "test_two.hy")
        (.assertIs self (get report "attempts" -1 "acceptance" "passed") True))
      (.assertEqual self (len forks) 2)
      (.assertNotEqual self (get forks 0) (get forks 1))
      (for [path forks]
        (.assertNotEqual self (git path "rev-parse" "HEAD") base)
        (.assertEqual self (git path "show" "HEAD:value.hy") "(setv value 2)")
        (setv checked (check-fixture path ["test_two"]))
        (.assertIs self (get checked "passed") True (get checked "log"))
        (.assertEqual self (get checked "tests") 1))
      (.assertEqual self (Path (get result "returned_repository" "root")) (get forks 0))
      (.assertEqual self (git root "show" "candidate:value.hy") "(setv value 2)")
      (.assertEqual self (git root "symbolic-ref" "HEAD") "refs/heads/main")
      (.assertEqual self (git root "rev-parse" "HEAD") base)
      (.assertEqual self (git root "show" "main:value.hy") "(setv value 1)"))))
