(import unittest)
(import inspect [signature])
(import unittest.mock [patch])
(import run_budget :as rb)

(defclass ChildWallClockBudgetTests [unittest.TestCase]
  (defn test_child_deadline_shortens_but_never_extends_parent [self]
    (setv allocate (getattr rb "allocate" None))
    (self.assertTrue (callable allocate) "run_budget.allocate must be available")
    (self.assertIn "seconds" (. (signature allocate) parameters)
      "allocate must accept an optional :seconds deadline")
    (setv now [100])
    (with [_ (patch.object rb "monotonic" (fn [] (get now 0)))
           _ (rb.run-budget 14 30)]
      (setv (get now 0) 106)
      (setv child (allocate 6 :seconds 5))
      (setv (get now 0) 108)
      (with [_ child]
        (self.assertEqual (rb.time-limit) 5 "The child countdown starts at entry")
        (setv (get now 0) 112)
        (self.assertEqual (rb.time-limit) 1)
        (setv (get now 0) 113)
        (with [_ (self.assertRaises ValueError)]
          (rb.time-limit)))
      (self.assertEqual (rb.time-limit) 17 "Leaving the expired child restores the parent")
      (setv (get now 0) 120)
      (with [_ (allocate 6 :seconds 25)]
        (self.assertEqual (rb.time-limit) 10 "A longer request cannot extend the parent deadline")
        (setv (get now 0) 130)
        (with [_ (self.assertRaises ValueError)]
          (rb.time-limit))))))
