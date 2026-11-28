(import unittest hy releases)

(defclass ReviseSubtreeTests [unittest.TestCase]
  (defn setUp [self]
    (setv self.store (releases.open-store ":memory:"))
    (.addCleanup self self.store.close)
    (setv self.original '(max (min left middle) right)
          self.base (releases.commit! self.store
            {:name "median" :params ['left 'middle 'right]} self.original)
          self.parent (releases.revision self.store self.base))
    (.assertTrue self (callable (getattr releases (hy.mangle "revise-subtree!") None))
      "releases must expose a callable revise-subtree!")
    (setv self.edit releases.revise-subtree!))

  (defn revision-count [self]
    (get (.fetchone (.execute self.store "SELECT COUNT(*) FROM revisions")) 0))

  (defn test_persists_children_at_form_diff_paths [self]
    (for [[path before after wanted] [
          [[1 2] 'middle '(max middle right) '(max (min left (max middle right)) right)]
          [[0] 'max 'min '(min (min left middle) right)]
          [[] self.original '(min left (max middle right) right) 'left]]]
      ;; The root case below uses a leaf replacement so form-diff reports [].
      (when (= path []) (setv after wanted))
      (with [(.subTest self :path path)]
        (setv child-id (self.edit self.store self.base path before after))
        (.assertIsInstance self child-id str)
        (.assertNotEqual self child-id self.base)
        (setv child (releases.revision self.store child-id))
        (.assertEqual self (get child :parent) self.base)
        (.assertEqual self (get child :form) wanted)
        (.assertEqual self (get child :name) (get self.parent :name))
        (.assertEqual self (get child :params) (get self.parent :params))
        (.assertEqual self (releases.form-diff self.original (get child :form))
          [{:path path :before before :after after}])
        (.assertEqual self (releases.revision self.store self.base) self.parent)))
    (.assertEqual self (.revision-count self) 4))

  (defn test_rejects_bad_edits_without_creating_revisions [self]
    (for [[label path before after] [
          ["stale" [1] '(max left middle) '(min middle right)]
          ["negative" [-1] 'right 'left]
          ["boolean" [True] '(min left middle) 'left]
          ["out of range" [3] 'right 'left]
          ["leaf descent" [2 0] 'r 'left]
          ["invalid program" [0] 'max 'not-an-operator]]]
      (with [(.subTest self :case label)]
        (setv count-before (.revision-count self))
        (with [(.assertRaises self ValueError)]
          (self.edit self.store self.base path before after))
        (.assertEqual self (.revision-count self) count-before)
        (.assertEqual self (releases.revision self.store self.base) self.parent)))))

(when (= __name__ "__main__") (unittest.main))
