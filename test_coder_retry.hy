(import unittest)
(import coder [coder])
(import inference [configure standard])
(import programs [RepairLimit clamp-goal evaluate read-revision repository])

(defn counterexamples [prompt]
  (lfor line (.splitlines prompt) :if (.startswith line "clamp(") line))

(defclass CoderRetryTests [unittest.TestCase]
  (defn test_first_counterexample_then_full_current_diagnosis [self]
    (setv prompts []
          partial "(min upper value)"
          fixed "(min upper (max lower value))")
    (defn invoke [policy prompt]
      (.append prompts prompt)
      {"source" (if (= (len prompts) 1) partial fixed) "fixture" True})
    (setv repo (configure (repository None clamp-goal) invoke standard)
          initial-failures (evaluate (get repo :history 0) clamp-goal)
          retry-failures (evaluate (read-revision partial (get clamp-goal :params)) clamp-goal))
    (.assertGreater self (len initial-failures) 1)
    (.assertGreater self (len retry-failures) 1)
    (.assertNotEqual self initial-failures retry-failures)
    (setv result (coder repo clamp-goal))
    (.assertEqual self (len prompts) 2)
    (.assertEqual self (counterexamples (get prompts 0)) (cut initial-failures 0 1))
    (.assertEqual self (counterexamples (get prompts 1)) retry-failures)
    (.assertIn self (+ "Current Hy expression: " partial) (.splitlines (get prompts 1)))
    (.assertEqual self (len (get clamp-goal :examples)) 6)
    (.assertEqual self (evaluate (get result :history -1) clamp-goal) []))

  (defn test_unsolved_clamp_stops_after_three_proposals [self]
    (setv prompts [])
    (defn invoke [policy prompt]
      (.append prompts prompt)
      (.assertLessEqual self (len prompts) 3 "A fourth proposal exceeded the repair budget")
      {"source" "(max lower value)" "fixture" True})
    (setv repo (configure (repository None clamp-goal) invoke standard))
    (with [(.assertRaises self RepairLimit)]
      (coder repo clamp-goal))
    (.assertEqual self (len prompts) 3)))

(when (= __name__ "__main__")
  (unittest.main))
