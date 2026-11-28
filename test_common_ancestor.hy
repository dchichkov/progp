(import unittest)
(import releases [open-store commit!])
(import parallel [median-goal])

(defclass CommonAncestorTests [unittest.TestCase]
  (defn test-nearest-common-ancestor [self]
    (import releases [common-ancestor])
    (setv store (open-store ":memory:"))
    (.addCleanup self store.close)
    (setv root (commit! store median-goal '(max left middle))
          base (commit! store median-goal '(min left middle) root)
          left-tip (commit! store median-goal 'left base)
          right-branch (commit! store median-goal 'right base)
          right-tip (commit! store median-goal 'left right-branch)
          other-root (commit! store median-goal 'left)
          changes store.total-changes)
    (.assertNotEqual self left-tip right-tip)
    (for [[a b expected] [[left-tip right-tip base]
                          [right-tip left-tip base]
                          [base right-tip base]
                          [right-tip base base]
                          [right-tip right-tip right-tip]
                          [root other-root None]
                          [right-tip other-root None]]]
      (with [(.subTest self :a a :b b)]
        (if (is expected None)
          (.assertIsNone self (common-ancestor store a b))
          (.assertEqual self (common-ancestor store a b) expected))))
    (.assertEqual self store.total-changes changes)))

(when (= __name__ "__main__") (unittest.main))
