(import contextlib [redirect-stdout])
(import io [StringIO])
(import unittest)
(import coder [coder])
(import agent_forms [source-of commit-agent! compile-agent])
(import researcher [experiment fixture search-tasks fresh-tasks trial variation-policy])
(import programs [repository clamp-goal])
(import releases [open-store revision])

(defclass Researcher [unittest.TestCase]
  (defn setUp [self]
    (setv self.store (open-store ":memory:") quiet (redirect-stdout (StringIO)))
    (.addCleanup self self.store.close)
    (quiet.__enter__)
    (.addCleanup self quiet.__exit__ None None None))

  (defn test-native-coder-parity [self]
    (defn exercise [run]
      (setv replies (iter ["value" "(min upper (max lower value))"])
            repo (repository (fn [prompt] (next replies)) clamp-goal))
      (get (run repo clamp-goal) :history))
    (.assertEqual self (exercise coder) (exercise (compile-agent coder.agent-form))))

  (defn test-grammar-and-repair-limit [self]
    (for [source ["(defagent coder [repo goal] (until (satisfies? repo goal) (test! repo)) repo)"
                  "(defagent coder [repo goal] (until (satisfies? repo goal) (print repo)) repo)"
                  "(defagent coder [repo goal] (unless (satisfies? repo goal) (revise! repo goal (hidden goal))) repo)"
                  "(defagent coder [repo goal] #x repo)"]]
      (with [(.assertRaises self ValueError)] (commit-agent! self.store source)))
    (setv result (trial (compile-agent coder.agent-form) (get search-tasks 0)
                        (fn [policy prompt] {"fixture" True "source" "value"})))
    (.assertFalse self (get result "solved"))
    (.assertEqual self (get result "calls") 3))

  (defn test-selection-and-lineage [self]
    (defn offline [policy prompt]
      (when (= policy variation-policy)
        (for [task fresh-tasks] (.assertNotIn self (get task :contract) prompt)))
      {"fixture" True "source" (fixture policy prompt)})
    (setv report (experiment self.store offline) base (get report "incumbent"))
    (.assertEqual self base (get report "winner"))
    (.assertEqual self (len (get report "search")) 3)
    (.assertEqual self (len (get report "confirmation")) 2)
    (for [score (get report "confirmation")]
      (.assertEqual self (get score "solved") 2)
      (.assertEqual self (lfor item (get score "trials") (get item "hidden_cases")) [625 625]))
    (for [fork (get report "forks")]
      (.assertEqual self (get (revision self.store (get fork "revision")) :parent) base)))

  (defn test-visible-pass-can-fail-holdout [self]
    (setv goal (| clamp-goal {:examples [[[3 0 5] 3]] :holdout [[[9 0 5] 5]]})
          result (trial (compile-agent coder.agent-form) goal None))
    (.assertEqual self (get result "calls") 0)
    (.assertFalse self (get result "solved"))))

(when (= __name__ "__main__") (unittest.main))
