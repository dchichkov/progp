(import tempfile unittest)
(import pathlib [Path])
(import unittest.mock [patch])
(import git_publish [git])
(import harness_evolution :as bench)
(import test_harness_evolution_stateful [fixture-study])

(defclass SeedIsolation [unittest.TestCase]
  (defn test_incumbent_and_successor_get_only_committed_seed_content [self]
    (setv original bench.seed-project)
    (defn prepare [root #* args]
      (setv value (original root #* args))
      (when (= root.name "heldout-seed")
        (.write-text (/ root "operator-scratch") "local untracked scratch")
        (.write-text (/ root ".git" "fixture-transient") "local administration"))
      value)
    (with [tmp (tempfile.TemporaryDirectory) _ (patch.object bench "seed_project" :new prepare)]
      (setv out (/ (Path tmp) "study") r (fixture-study out {"stateful" True})
            seed (/ out "heldout-seed") base (git seed "rev-parse" "HEAD"))
      (.assertTrue self (.exists (/ seed "operator-scratch")))
      (for [rev [(get r "incumbent") (get r "winner")]]
        (setv row (get r "benchmarks" (+ "heldout/" rev) 0)
              root (/ (. (Path (get row "report")) parent parent) "project"))
        (.assertEqual self (git root "rev-parse" "main") base)
        (.assertEqual self (git root "rev-parse" "candidate") (get row "commit"))
        (.assertFalse self (.exists (/ root "operator-scratch")) "Untracked seed scratch reached a benchmark repair.")
        (.assertFalse self (.exists (/ root ".git" "fixture-transient")) "Git administrative state reached a benchmark repair.")))))
