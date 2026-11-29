(import tempfile unittest)
(import pathlib [Path])
(import unittest.mock [patch])
(import harness_evolution :as bench)
(import project_fixture [check-fixture])

(defclass QueueComparisonOutcomes [unittest.TestCase]
  (defn test_receipt_requires_the_expected_control_failure_and_exact_suite_runs [self]
    (for [variant ["normal" "wrong-stale" "wrong-current"]]
      (with [_ (self.subTest :variant variant) tmp (tempfile.TemporaryDirectory)]
        (setv seen [] out (Path tmp))
        (defn check [checkout modules]
          (setv path (Path checkout))
          (when (in path.parent.name ["generic" "directed"])
            (.append seen [path.parent.name path.name (get modules 0)]))
          (when (and (= path.parent.name "generic") (= path.name "final"))
            (cond (and (= variant "wrong-stale") (= modules ["test_queue_stale"]))
                  (.write-text (/ path "test_queue_stale.hy")
                    "(import unittest) (defclass Bad [unittest.TestCase] (defn test_stale [self] (.fail self \"stale completion lost\")))")
                  (and (= variant "wrong-current") (= modules ["test_queue_current"]))
                  (.write-text (/ path "test_queue_current.hy")
                    "(import unittest) (defclass Broken [unittest.TestCase] (defn test_current [self] (raise (RuntimeError \"fixture process failure\"))))")))
          (check-fixture path modules))
        (with [_ (patch.object bench "check_project" :new check)]
          (if (!= variant "normal")
            (with [_ (.assertRaises self ValueError)] (bench.compare-queue-evidence out))
            (do
              (setv result (bench.compare-queue-evidence out))
              (for [arm ["directed" "generic"]]
                (.assertEqual self (get result arm "test-runs") 4)
                (.assertCountEqual self (lfor item seen :if (= (get item 0) arm) (cut item 1 None))
                  (lfor folder ["first" "final"] module ["test_queue_stale" "test_queue_current"] [folder module])))
              (setv final (get result "generic" "final-checks"))
              (.assertTrue self (get final "acceptance" "passed"))
              (.assertFalse self (get final "regression" "passed"))
              (.assertTrue self (bench.current-diagnostic? (get final "regression" "log"))))))))))
