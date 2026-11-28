(import operator unittest)
(import pathlib [Path])
(import tempfile [TemporaryDirectory])
(import prog_eval [compile-prog read-prog])
(import prog_store [Space])
(import releases [common-ancestor lineage open-store])

(defclass MergePrograms [unittest.TestCase]
  (defn test-integrate-independent-revisions-and-reopen [self]
    (with [folder (TemporaryDirectory)]
      (setv path (/ (Path folder) "space.sqlite3") db (open-store (str path))
            caps {"+" operator.add} space (Space db caps)
            base (.commit space (read-prog "(defprog combine [x] (+ (+ x 0) 0))"))
            left (.edit space base [3 1 2] '0 '1) right (.edit space base [3 2] '0 '2)
            source (.read-text (.with-name (Path __file__) "integrate.arti"))
            integrate (compile-prog (read-prog source) (.operations space))
            paths [])
      (.authorize space "test" "combine" "passes" (fn [rev] (in (rev 5) [5 8])))
      (.activate space "test" base None)
      (defn activate [old rev] (.activate space "test" rev old.id) rev)
      (defn approve [changes]
        (.extend paths (gfor change changes (get change :path)))
        True)
      (try
        (.assertEqual self (. (integrate base left right (fn [_] False) activate) id) base.id)
        (.assertEqual self (. (.active space "test" "combine") id) base.id)
        (setv combined (integrate base left right approve activate))
        (.assertEqual self paths [[3 1 2] [3 2]])
        (.assertEqual self (combined 5) 8)
        (.assertEqual self (left 5) 6)
        (.assertEqual self (right 5) 7)
        (setv other (.edit space base [3 2] '0 '4))
        (with [(.assertRaisesRegex self ValueError "conflict")]
          (.merge space other right))
        (setv reverse (.merge space right left))
        (with [(.assertRaisesRegex self ValueError "ambiguous")]
          (.merge space reverse combined))
        (finally (.close db)))
      (setv reopened (open-store (str path)) fresh (Space reopened caps))
      (try
        (.assertEqual self ((.active fresh "test" "combine") 10) 13)
        (.assertEqual self (set (lineage reopened combined.id)) #{base.id left.id right.id combined.id})
        (.assertEqual self (common-ancestor reopened right.id combined.id) right.id)
        (.assertEqual self (. (.merge fresh (.load fresh right.id) (.load fresh combined.id)) id) combined.id)
        (finally (.close reopened))))))
