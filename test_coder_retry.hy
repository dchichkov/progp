(import unittest)
(import coder [coder])
(import programs [repository clamp-goal])

(defclass RepairEvidence [unittest.TestCase]
  (defn test-retry-with-all-failures [self]
    (setv prompts [] replies (iter ["(max lower value)" "(min upper (max lower value))"]))
    (defn propose [prompt] (.append prompts prompt) (next replies))
    (setv repo (coder (repository propose clamp-goal) clamp-goal))
    (.assertEqual self (get repo :failures) [])
    (.assertEqual self (len prompts) 2)
    (.assertIn self "clamp(9, 0, 5)" (get prompts 0))
    (.assertNotIn self "clamp(8, 4, 4)" (get prompts 0))
    (for [failure ["clamp(9, 0, 5)" "clamp(8, 4, 4)"]]
      (.assertIn self failure (get prompts 1)))))
