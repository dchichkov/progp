(import operator unittest)
(import hy releases)
(import prog_eval [compile-prog])
(import prog_store [Space])

(defclass TestSpaceHistory [unittest.TestCase]
  (defn test_history_of_disjoint_merge [self]
    (setv db (releases.open-store ":memory:"))
    (self.addCleanup db.close)
    (setv space (Space db {"+" operator.add "*" operator.mul})
          ops (space.operations))
    (self.assertTrue (callable (getattr space "history" None)) "Space.history must exist")
    (self.assertIn "history" ops)
    (self.assertTrue (callable (get ops "history")))

    (setv root (space.commit "(defprog score [x] (+ (* x 2) 1))")
          left (space.commit "(defprog score [x] (+ (* x 3) 1))" root)
          right (space.commit "(defprog score [x] (+ (* x 2) 4))" root)
          merged (space.merge left right)
          trace (compile-prog (hy.read "(defprog trace [rev] (history rev))") ops)
          ids (trace merged))
    (self.assertIsInstance ids list)
    (self.assertCountEqual ids [merged.id left.id right.id root.id])
    (self.assertEqual (get ids 0) merged.id)
    (self.assertEqual ids (releases.lineage db merged.id))
    (self.assertEqual (space.history merged) ids)

    (setv other-db (releases.open-store ":memory:"))
    (self.addCleanup other-db.close)
    (setv other (Space other-db {})
          mismatched (merged._replace :source left.source))
    (with [(self.assertRaises ValueError)]
      (other.history merged))
    (with [(self.assertRaises ValueError)]
      (space.history mismatched))))
