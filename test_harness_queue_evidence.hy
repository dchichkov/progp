(import inspect tempfile unittest)
(import pathlib [Path])
(import unittest.mock [patch])
(import harness_evolution)
(import project_fixture [check-fixture])

(defn fixture-study [out options]
  (with [project-check (patch "project_agent.check_project" :side-effect check-fixture)
         study-check (patch "harness_evolution.check_project" :side-effect check-fixture)]
    (harness_evolution.study out None #** options)))

(defn field [test record name]
  (.assertIsInstance test record dict)
  (.assertIn test name record)
  (get record name))

(defn queue-checkout [test row key]
  (setv value (field test row key))
  (.assertIsInstance test value str)
  (setv checkout (Path value))
  (for [filename ["attempt_queue.hy" "test_queue_stale.hy" "test_queue_current.hy"]]
    (.assertTrue test (.is-file (/ checkout filename)) (str (/ checkout filename))))
  checkout)

(defn queue-suites [checkout]
  [(check-fixture checkout ["test_queue_stale"])
   (check-fixture checkout ["test_queue_current"])])

(defclass FixturePreflight [unittest.TestCase]
  (defn test_recorded_study_uses_the_local_checker [self]
    (with [temp (tempfile.TemporaryDirectory)]
      (setv report (fixture-study (/ (Path temp) "study") {})
            next-job (field self report "next")
            receipt (Path (field self next-job "report")))
      (.assertEqual self (field self next-job "backend") "fixture")
      (.assertEqual self (field self next-job "revision") (field self report "winner"))
      (.assertEqual self (field self next-job "heldout-inputs") 79)
      (.assertTrue self (.is-file receipt)))))

(defclass QueueEvidence [unittest.TestCase]
  (defn test_actual_regression_diagnostic_repairs_the_same_first_patch [self]
    (.assertIn self "queue_evidence" (. (inspect.signature harness_evolution.study) parameters)
      "study needs an opt-in recorded queue evidence comparison")
    (with [temp (tempfile.TemporaryDirectory)]
      (setv report (fixture-study (/ (Path temp) "study") {"queue_evidence" True})
            comparison (field self report "queue-evidence")
            directed (field self comparison "directed")
            generic (field self comparison "generic")
            sources [] final-results [])
      (.assertTrue self (field self directed "seed"))
      (.assertEqual self (field self directed "seed") (field self generic "seed"))
      (for [[arm row] [["directed" directed] ["generic" generic]]]
        (with [(.subTest self :arm arm)]
          (.assertEqual self (field self row "edit-attempts") 1)
          (.assertGreaterEqual self (field self row "test-runs") 2)
          (setv first (queue-checkout self row "first-checkout")
                [stale current] (queue-suites first)
                log (field self row "first-regression-log")
                prompt (field self row "edit-prompt")
                deliveries (field self row "directed-diagnostic-deliveries"))
          (.append sources (.read-text (/ first "attempt_queue.hy")))
          (.assertTrue self (field self stale "passed") (field self stale "log"))
          (.assertFalse self (field self current "passed"))
          (setv assertions (lfor line (.splitlines (field self current "log"))
                                 :if (and (in "AssertionError:" line) (in "current attempt" line)) line))
          (.assertEqual self (len assertions) 1 (field self current "log"))
          (setv diagnostic (.strip (get assertions 0)))
          (.assertIn self diagnostic log)
          (.assertIsInstance self prompt str)
          (.assertTrue self prompt)
          (if (= arm "directed")
            (do (.assertEqual self deliveries [log])
                (.assertIn self diagnostic prompt))
            (do (.assertEqual self deliveries [])
                (.assertNotIn self diagnostic prompt)))
          (setv [final-stale final-current] (queue-suites (queue-checkout self row "final-checkout")))
          (.append final-results [(field self final-stale "passed") (field self final-current "passed")])))
      (.assertEqual self (len sources) 2)
      (.assertEqual self (get sources 0) (get sources 1) "the arms must start from the same first patch")
      (.assertEqual self (len final-results) 2)
      (.assertEqual self (get final-results 0) [True True])
      (.assertNotEqual self (get final-results 1) [True True]))))
