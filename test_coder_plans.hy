(import unittest)
(import contextlib [closing redirect-stdout])
(import io [StringIO])
(import pathlib [Path])
(import tempfile [TemporaryDirectory])
(import agent_forms [commit-agent! load-agent compile-agent source-of])
(import coder [coder])
(import evolve_coder [evolution experiment fixture repair-loop coder-repository])
(import inference [CallBudget])
(import programs [clamp-goal repository satisfies? RepairLimit])
(import releases [open-store revision])
(import researcher [variation-policy])

(defclass CoderPlans [unittest.TestCase]
  (defn setUp [self]
    (setv self.store (open-store ":memory:") quiet (redirect-stdout (StringIO)))
    (.addCleanup self self.store.close)
    (quiet.__enter__)
    (.addCleanup self quiet.__exit__ None None None))

  (defn test-stored-recursion-rechecks-the-whole-goal [self]
    (setv lower (| clamp-goal {:examples [[[-1 0 5] 0]]})
          upper (| clamp-goal {:examples [[[8 0 5] 5]]})
          goals [lower [upper]]
          replies ["(max lower value)" "(min upper value)" "(min upper (max lower value))"]
          source (source-of coder.agent-form)
          ident (commit-agent! self.store source)
          plan (commit-agent! self.store "(defagent bounds [repo lower upper] (coder repo [lower upper]) repo)"))
    (for [exercise [(fn [repo] ((load-agent self.store ident) repo goals))
                    (fn [repo] ((load-agent self.store plan) repo lower upper))]]
      (setv pending (iter replies)
            repo (repository (fn [_] (next pending)) (| clamp-goal {:initial 'value})))
      (.assertIs self (exercise repo) repo)
      (.assertEqual self (lfor rev (cut (get repo :history) 1 None) (get rev :source)) replies)
      (.assertTrue self (satisfies? repo goals))
      (.assertTrue self (satisfies? repo clamp-goal))))

  (defn test-recursion-shares-the-outer-repair-limit [self]
    (setv repo (repository (fn [_] "value") clamp-goal))
    (with [(.assertRaises self RepairLimit)] (coder repo [[clamp-goal]]))
    (.assertEqual self (len (get repo :history)) 4)
    (for [step ["(coder repo goal)" "(coder repo missing)" "(for [x goal] (print x))"]]
      (with [(.assertRaises self ValueError)]
        (commit-agent! self.store f"(defagent coder [repo goal] {step} repo)"))))

  (defn test-evolution-runs-the-revised-editor-and-reloads-the-plan [self]
    (setv edits [])
    (defn invoke [policy prompt]
      (when (= policy variation-policy) (.append edits prompt))
      {"source" (fixture policy prompt) "fixture" True})
    (with [tmp (TemporaryDirectory)]
      (setv path (/ (Path tmp) "revisions.db"))
      (with [db (closing (open-store path))]
        (setv repo (experiment db invoke)
              [seed first second] (get repo :history)
              plan (commit-agent! db (source-of evolution)))
        (.assertEqual self (get first :parent) (get seed :id))
        (.assertEqual self (get second :parent) (get first :id))
        (.assertEqual self (len edits) 2)
        ;; The seed edits with examples. Its child edits with a failing benchmark observation.
        (.assertIn self "['Repair clamp" (get edits 0))
        (.assertIn self "Solved: False" (get (.splitlines (get edits 1)) -1))
        (.assertTrue self (satisfies? repo (get repo :goal)))
        ((load-agent db plan) repo (get repo :goal))
        (.assertEqual self (len edits) 2))
      (with [db (closing (open-store path))]
        (.assertTrue self (callable (load-agent db plan)))
        (.assertEqual self (get (revision db (get second :id)) :parent) (get first :id)))))

  (defn test-invalid-emitted-definition-preserves-the-current-revision [self]
    (setv initial (commit-agent! self.store (repair-loop '(diagnose repo)))
          suite [{:contract "repair" :examples ["repair"] :judge (fn [_] ["fails"])}]
          repo (coder-repository self.store initial suite
                 (fn [policy prompt] {"source" "(import os)" "fixture" True}) (CallBudget 1)))
    (with [(.assertRaises self ValueError)] ((compile-agent evolution) repo suite))
    (.assertEqual self (lfor item (get repo :history) (get item :id)) [initial])
    (with [(.assertRaisesRegex self RuntimeError "budget")] ((compile-agent evolution) repo suite))))

(when (= __name__ "__main__") (unittest.main))
