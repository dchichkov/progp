(import inspect subprocess unittest)
(import pathlib [Path])
(import tempfile [TemporaryDirectory])
(import threading [current-thread])
(import unittest.mock [patch])
(import proc project_agent)
(import project_fixture [check-fixture replay])

(setv baseline-file "test_arithmetic_baseline.hy"
      acceptance-file "test_arithmetic_repair.hy"
      source-file "arithmetic_fixture.hy"
      baseline-test #[[(import unittest)
(import arithmetic_fixture [total])
(defclass Baseline [unittest.TestCase]
  (defn test_zero [self]
    (.assertEqual self (total 7 0) 7)))
]]
      acceptance-test #[[(import unittest)
(import arithmetic_fixture [total])
(defclass Repair [unittest.TestCase]
  (defn test_adds_both_operands [self]
    (.assertEqual self (total 7 3) 10)))
]])

(defn git [root #* args]
  (. subprocess (run ["git" "-C" (str root) #* args]
                      :check True :capture_output True :text True) stdout))

(defn repair-fixture [case [supervise None]]
  (with [folder (TemporaryDirectory)]
    (setv root (/ (Path folder) "repo") out (/ (Path folder) "run"))
    (.mkdir root)
    (git root "init" "-q")
    (git root "config" "user.name" "Fixture Author")
    (git root "config" "user.email" "fixture@progp.test")
    (.write-text (/ root source-file)
      (+ ";; " root.parent.name "\n(defn total [left right] (- left right))\n"))
    (.write-text (/ root baseline-file) baseline-test)
    (.write-text (/ root "GUIDELINES.md")
      "Return one sentence grounded in a specific detail, followed by a score from 1 to 10.\n")
    (git root "add" "--all")
    (git root "-c" "commit.gpgsign=false" "commit" "-qm" "Pin arithmetic and its regression test")
    (setv base (.strip (git root "rev-parse" "HEAD"))
          claim "Make total add both operands."
          invoke (replay
            `(milestone ~claim [~source-file] "Cover negative operands.")
            `(acceptance ~acceptance-file ~acceptance-test)
            `(edits (replace ~source-file "(- left right)" "(+ left right)"))
            '(review "Using addition makes the two-operand rule explicit." 8))
          baseline-name (hy.mangle "baseline!"))
    (with [ci (patch "project_agent.check_project" :side-effect check-fixture)
           baseline (patch.object project_agent baseline-name
                      :wraps (getattr project_agent baseline-name))]
      (defn answer [process]
        (supervise process ci baseline))
      (project_agent.experiment root base ["GUIDELINES.md"] claim invoke out
        :branch "repair" #** (if (is supervise None) {} {"supervisor" answer}))
      (.assertEqual case baseline.call_count 1))
    (setv ref "refs/heads/repair"
          published (subprocess.run ["git" "-C" (str root) "rev-parse" "--verify" ref]
                      :capture_output True :text True))
    (.assertEqual case published.returncode 0 (.read-text (/ out "report.json")))
    (.assertEqual case (.strip (git root "rev-parse" (+ ref "^"))) base)
    (.assertIn case "\ngpgsig " (git root "cat-file" "commit" ref))
    (setv tree (/ (Path folder) "published"))
    (.mkdir tree)
    (for [path [source-file baseline-file]]
      (.write-text (/ tree path) (git root "show" (+ ref ":" path))))
    (.write-text (/ tree acceptance-file) acceptance-test)
    (setv checked (check-fixture tree (project_agent.test-modules [baseline-file acceptance-file])))
    (.assertEqual case (get checked "tests") 2 (get checked "log"))
    (.assertTrue case (get checked "passed") (get checked "log"))))

(defn baseline-request-id [case process]
  (setv view (proc.observe process)
        request (.get view "request"))
  (.assertEqual case (.get view "status") "waiting" view)
  (.assertIsInstance case request dict view)
  (.assertEqual case (.get request "name") "baseline-ci" view)
  (setv ident (or (.get request "id") (.get request "request-id") (.get view "request-id")))
  (.assertIsInstance case ident str view)
  (.assertTrue case ident view)
  ident)

(defclass FixturePreflight [unittest.TestCase]
  (defn test_default_entry_publishes_a_signed_repair [self]
    (repair-fixture self)))

(defclass BaselineRequest [unittest.TestCase]
  (defn test_only_an_authorized_reply_runs_baseline_ci [self]
    (.assertIn self "supervisor" (. (inspect.signature project_agent.experiment) parameters))
    (setv owner (current-thread) visits [])
    (defn supervise [process ci baseline]
      (.append visits process)
      (.assertIs self (current-thread) owner)
      (setv ident (baseline-request-id self process))
      (.assertEqual self baseline.call_count 0)
      (.assertEqual self ci.call_count 0)
      (with [(.assertRaises self #(ValueError TypeError))]
        (proc.reply! process ident {"passed" True "tests" 1}))
      (.assertEqual self (baseline-request-id self process) ident)
      (.assertEqual self baseline.call_count 0)
      (.assertEqual self ci.call_count 0)
      (proc.reply! process ident "run")
      (.assertEqual self baseline.call_count 1)
      (.assertGreater self ci.call_count 0)
      (setv checks ci.call_count)
      (with [(.assertRaises self ValueError)]
        (proc.reply! process ident "run"))
      (.assertEqual self baseline.call_count 1)
      (.assertEqual self ci.call_count checks)
      process)
    (repair-fixture self supervise)
    (.assertEqual self (len visits) 1)))