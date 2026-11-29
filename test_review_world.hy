(import unittest)
(import importlib.util [find-spec])

(defclass ReviewWorldTests [unittest.TestCase]
  (defn test_demo_returns_distinct_pinned_review_outcomes [self]
    (self.assertIsNotNone (find-spec "review_world")
      "Ship the executable review_world.hy proof")
    (import review_world)
    (setv demo (getattr review_world "demo" None))
    (self.assertTrue (callable demo) "review_world must export demo()")

    (setv proof (demo))
    (self.assertIsInstance proof dict)
    (for [key ["old-revision" "new-revision" "old-result" "new-result" "events"]]
      (self.assertIn key proof))
    (self.assertTrue (get proof "old-revision"))
    (self.assertTrue (get proof "new-revision"))
    (self.assertNotEqual (get proof "old-revision") (get proof "new-revision")
      "Activation must select a different stored revision")
    (self.assertNotEqual (get proof "old-result") (get proof "new-result")
      "The waiting review must finish with old behavior while the later review uses the successor")
    (self.assertTrue (get proof "events") "Retain evidence of the interleaved reviews")))
