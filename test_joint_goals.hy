(import unittest)
(import coder [coder])
(import programs [clamp-goal repository satisfies?])

(defclass JointGoals [unittest.TestCase]
  (defn test-later-edit-can-break-an-earlier-goal [self]
    (setv lower (| clamp-goal {:contract "Keep lower" :examples [[[-2 0 5] 0]]})
          upper (| clamp-goal {:contract "Keep upper" :examples [[[9 0 5] 5]]})
          goals [lower [[] upper]]
          fixes (iter [["Keep upper" "(min upper value)"] ["Keep lower" "(min upper (max lower value))"]]))
    (defn propose [prompt]
      (setv [contract form] (next fixes))
      (.assertIn self contract prompt)
      form)
    (setv repo (repository propose clamp-goal))
    (.assertIs self (coder repo goals) repo)
    (.assertEqual self (len (get repo :history)) 3)
    (.assertTrue self (satisfies? repo goals))))
