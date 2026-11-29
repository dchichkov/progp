(import unittest)
(import threading [Barrier])
(import unittest.mock [patch])
(import audit [model-call])
(import prog_search [pmap])
(import run_budget :as rb)

(defn metered [_ prompt]
  {"usage" {"input_tokens" 3 "cached_input_tokens" 2 "output_tokens" 1}})

(defclass ChildTokenAllocationTests [unittest.TestCase]
  (defn allocator [self]
    (setv allocate (getattr rb "allocate" None))
    (self.assertTrue (callable allocate) "run_budget.allocate must expose a host context manager")
    allocate)

  (defn assert-ledger [self budget limit charged reserved left]
    (self.assertEqual (.snapshot budget)
      {"run-tokens" limit "tokens-charged" charged "tokens-reserved" reserved "tokens-left" left}))

  (defn test_allocation_preserves_parent_spend_and_refunds_unused_tokens [self]
    (setv allocate (self.allocator) policy {"output_limit" 5})
    (with [root (rb.run-budget 14 None)]
      (model-call metered policy "abc" "parent" "plan")
      (self.assert-ledger root 14 4 0 10)
      (with [(self.assertRaises ValueError)]
        (with [(allocate 11)]
          (self.fail "Allocation must not reset the parent's existing spend")))
      (with [(allocate 8)]
        (setv child (.get rb.active))
        (self.assertIsNot child root)
        (self.assert-ledger root 14 4 8 2)
        (self.assert-ledger child 8 0 0 8)
        (model-call metered policy "abc" "child" "edit")
        (with [(self.assertRaisesRegex ValueError "Run token budget")]
          (model-call metered policy "abc" "child" "edit"))
        (self.assert-ledger child 8 4 0 4))
      (self.assertIs (.get rb.active) root)
      (self.assert-ledger root 14 8 0 6)
      (with [(allocate 6)]
        (self.assert-ledger root 14 8 6 0))
      (self.assert-ledger root 14 8 0 6)))

  (defn test_nested_overage_and_exception_charge_ancestors_once [self]
    (setv allocate (self.allocator))
    (defn overage [_ prompt]
      {"usage" {"input_tokens" 7 "output_tokens" 2}})
    (defn disconnected [_ prompt]
      (raise (RuntimeError "fixture connection closed")))
    (with [root (rb.run-budget 19 None)]
      (with [(allocate 14)]
        (setv parent (.get rb.active))
        (with [(self.assertRaises ValueError)]
          (with [(allocate 15)]
            (self.fail "A child must fit its immediate parent even if the root has room")))
        (with [(allocate 6)]
          (setv child (.get rb.active))
          (self.assert-ledger parent 14 0 6 8)
          (model-call overage {"output_limit" 5} "abc" "child" "edit")
          (self.assert-ledger child 6 9 0 0))
        (self.assert-ledger parent 14 9 0 5)
        (with [(self.assertRaises ValueError)]
          (with [(allocate 6)]
            (self.fail "Metered overage must reduce the next sibling's allowance")))
        (with [(self.assertRaisesRegex RuntimeError "fixture connection closed")]
          (with [(allocate 5)]
            ;; Without usage, charge one estimated input token and two reserved output tokens.
            (model-call disconnected {"output_limit" 2} "abc" "child" "edit")))
        (self.assertIs (.get rb.active) parent)
        (self.assert-ledger parent 14 12 0 2))
      (self.assertIs (.get rb.active) root)
      (self.assert-ledger root 19 12 0 7)))

  (defn test_parallel_siblings_compete_for_one_parent [self]
    (setv allocate (self.allocator) start (Barrier 2) decided (Barrier 2))
    (defn worker [_]
      (.wait start 5)
      (setv admitted False)
      (try
        (with [(allocate 7)]
          (setv admitted True)
          ;; Keep the reservation open until the sibling attempts admission.
          (.wait decided 5))
        (except [ValueError]
          (when admitted (raise))
          (.wait decided 5)))
      admitted)
    (with [root (rb.run-budget 10 None)]
      (self.assertEqual (sum (pmap worker [1 2])) 1)
      (self.assert-ledger root 10 0 0 10)))

  (defn test_late_allocation_inherits_absolute_deadline [self]
    (setv allocate (self.allocator) ticks [100] calls [])
    (defn backend [_ prompt]
      (.append calls prompt)
      (metered None prompt))
    ;; Control only the clock; admission and accounting still use the real budget.
    (with [(patch "run_budget.monotonic" :new (fn [] (get ticks 0)))]
      (with [root (rb.run-budget 10 3)]
        (setv (get ticks 0) 102)
        (with [(allocate 6)]
          (self.assertEqual (rb.time-limit) 1)
          (self.assertEqual (get (.snapshot (.get rb.active)) "seconds-left") 1)
          (setv (get ticks 0) 103)
          (with [(self.assertRaisesRegex ValueError "wall-clock")]
            (model-call backend {"output_limit" 5} "abc" "child" "edit"))
          (self.assertEqual calls []))
        (self.assertIs (.get rb.active) root)
        (with [(self.assertRaisesRegex ValueError "wall-clock")]
          (rb.time-limit)))))

  (defn test_allocation_requires_active_budget_and_positive_integer_tokens [self]
    (setv allocate (self.allocator))
    (with [(self.assertRaises #(ValueError RuntimeError))]
      (with [(allocate 1)]
        (self.fail "Allocation must not create an independent root budget")))
    (with [root (rb.run-budget 10 None)]
      (for [invalid [None True 0 -1 2.0]]
        (with [(self.subTest :tokens invalid)]
          (with [(self.assertRaises ValueError)]
            (with [(allocate invalid)]
              (self.fail "Allocation must require a positive integer")))
          (self.assertIs (.get rb.active) root)
          (self.assert-ledger root 10 0 0 10))))))
