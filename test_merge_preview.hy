(import unittest hy releases)
(import hy.models [Expression])
(import parallel [median-goal])
(import releases [open-store commit!])

(defclass MergePreviewTests [unittest.TestCase]
  (defn test-forked-revisions [self]
    (setv preview (getattr releases (hy.mangle "merge-preview") None))
    (.assertTrue self (callable preview) "releases.merge-preview must be callable")
    (setv store (open-store ":memory:"))
    (.addCleanup self store.close)
    (setv root (commit! store median-goal '(max left middle))
          base (commit! store median-goal '(max (min left middle) (max middle right)) root)
          left-tip (commit! store median-goal '(min (min right left) (max middle right)) base)
          clean-tip (commit! store median-goal '(min (min left middle) (max left right)) base)
          divergent-tip (commit! store median-goal '(min (min middle right) (max middle right)) base)
          replacing-tip (commit! store median-goal '(max left (max middle right)) base)
          unrelated (commit! store median-goal '(min (min right left) (max middle right)))
          changes store.total-changes)
    (.execute store "PRAGMA query_only = ON")
    (try
      (setv clean (preview store left-tip clean-tip))
      (.assertEqual self clean
        {:base base :form '(min (min right left) (max left right)) :conflicts []})
      (.assertIsInstance self (get clean :form) Expression)
      (.assertEqual self (preview store clean-tip left-tip) clean)
      (with [(.subTest self :overlap "same paths")]
        (.assertEqual self (preview store left-tip divergent-tip)
          {:base base :form None
           :conflicts [{:path [1 1] :base 'left :left 'right :right 'middle}
                       {:path [1 2] :base 'middle :left 'left :right 'right}]}))
      (with [(.subTest self :overlap "ancestor and descendants")]
        (.assertEqual self (preview store left-tip replacing-tip)
          {:base base :form None
           :conflicts [{:path [1] :base '(min left middle) :left '(min right left) :right 'left}]})
        (.assertEqual self (preview store replacing-tip left-tip)
          {:base base :form None
           :conflicts [{:path [1] :base '(min left middle) :left 'left :right '(min right left)}]}))
      (with [(.assertRaises self ValueError)]
        (preview store left-tip unrelated))
      (finally
        (.assertEqual self store.total-changes changes)))))

(when (= __name__ "__main__") (unittest.main))
