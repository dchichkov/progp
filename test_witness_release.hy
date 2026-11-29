(import unittest)
(import types [SimpleNamespace])
(import prog_eval [read-prog])
(import witness_release [_probe])
(import witness_trials [ranking])

(defclass WitnessReleaseTest [unittest.TestCase]
  (defn test_gate_requires_a_real_current_proof [self]
    (defn pin [body] (SimpleNamespace :form (read-prog (+ "(defprog witness [prior] " body ")"))))
    (.assertFalse self (_probe (pin "prior") "reusable" False))
    (with [(.assertRaises self ValueError)]
      (_probe (pin "(check! 42)") "no-prior" False))
    (setv fresh (pin "(retry (fn [] (check! (request!))))"))
    (.assertTrue self (_probe fresh "no-prior" True))
    (.assertFalse self (_probe fresh "reusable" False)))

  (defn test_equal_counts_and_failed_checks_keep_the_incumbent [self]
    (setv tasks [{"name" "test"}]
          rows (lfor role ["incumbent" "candidate"]
                 {"task" "test" "role" role "status" "passed" "serial_requests" 3
                  "valid_observed_at_seconds" 1.0}))
    (.assertEqual self (get (ranking rows tasks 1) "selected") "incumbent")
    (setv (get rows 1 "serial_requests") 2)
    (.assertEqual self (get (ranking rows tasks 1) "selected") "candidate")
    (setv (get rows 1 "status") "holdout-failed")
    (.assertEqual self (get (ranking rows tasks 1) "selected") "incumbent")))
