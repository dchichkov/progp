(import unittest)
(import parallel [median-goal])
(import releases [open-store commit!])

(defclass RevisionDiffTests [unittest.TestCase]
  (defn test-ancestor-relative-patches [self]
    (import releases [revision-diff])
    (setv store (open-store ":memory:"))
    (.addCleanup self store.close)
    (setv root (commit! store median-goal '(max left middle))
          base (commit! store median-goal '(min left middle) root)
          left-tip (commit! store median-goal '(min left right) base)
          right-parent (commit! store median-goal 'middle base)
          right-tip (commit! store median-goal '(max middle right) right-parent)
          unrelated (commit! store median-goal '(max middle right))
          changes store.total-changes
          left-patch ["--- base" "+++ left" "@@ -1 +1 @@" "-(min left middle)" "+(min left right)"]
          right-patch ["--- base" "+++ right" "@@ -1 +1 @@" "-(min left middle)" "+(max middle right)"])
    (.execute store "PRAGMA query_only = ON")
    (try
      (.assertEqual self (revision-diff store left-tip right-tip)
        {:base base :left left-patch :right right-patch})
      (.assertEqual self (revision-diff store base right-tip)
        {:base base :left [] :right right-patch})
      (.assertEqual self (revision-diff store left-tip base)
        {:base base :left left-patch :right []})
      (with [(.assertRaisesRegex self ValueError "(?i)(no (common|shared) ancestor|unrelated)")]
        (revision-diff store right-tip unrelated))
      (finally
        (.assertEqual self store.total-changes changes)))))

(when (= __name__ "__main__") (unittest.main))
