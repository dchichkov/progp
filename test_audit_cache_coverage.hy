(import audit json sys unittest)
(import audit [Journal model-call])
(import contextlib [redirect-stdout])
(import io [StringIO])
(import pathlib [Path])
(import project_agent [policy])
(import tempfile [TemporaryDirectory])
(import unittest.mock [patch])

(setv generated-prompt "generated-cache-coverage-prompt"
      generated-reply "generated-cache-coverage-reply")

(defclass TimingFixture [unittest.TestCase]
  (defn setUp [self]
    (setv folder (TemporaryDirectory))
    (.addCleanup self folder.cleanup)
    (setv self.journal-path (/ (Path folder.name) "activity.sqlite3")
          records [["edit" {"input_tokens" 120 "cached_input_tokens" 0}]
                   ["edit" {"input_tokens" 60}]
                   ["edit" None]
                   ["test" {"input_tokens" 90 "input_tokens_details" {"cached_tokens" 30}}]]
          usages (iter (lfor [stage usage] records usage)))
    (defn provider [call-policy prompt]
      (setv reply {"source" (+ "(quote " generated-reply ")") "subscription" True}
            usage (next usages))
      (when (is-not usage None)
        (setv (get reply "usage") usage))
      reply)
    (setv journal (Journal provider self.journal-path "fixture"))
    (for [[stage usage] records]
      (model-call journal policy generated-prompt "project-coder" stage)))

  (defn read-timing [self]
    (setv output (StringIO))
    (try
      (with [(patch.object sys "argv" ["audit.hy" (str self.journal-path) "--timing"])]
        (with [(redirect-stdout output)]
          (audit.main)))
      (except [error SystemExit]
        (.fail self (+ "Timing CLI exited: " (str error)))))
    (setv raw (.getvalue output))
    (try
      (setv report (json.loads raw))
      (except [error json.JSONDecodeError]
        (.fail self (+ "Expected a JSON timing report: " (str error)))))
    (.assertIsInstance self report dict)
    [report raw])

  (defn assert-run-totals [self report]
    (setv totals (.get report "cache_usage"))
    (.assertIsInstance self totals dict)
    (for [[key expected] [["total_calls" 4] ["calls_with_cache_usage" 2]
                          ["cached_input_tokens" 30] ["uncached_input_tokens" 180]]]
      (.assertEqual self (.get totals key) expected key))))

(defclass FixturePreflight [TimingFixture]
  (defn test_generated_journal_is_readable_via_timing_cli [self]
    (setv [report raw] (self.read-timing))
    (.assertEqual self (lfor call (.get report "calls" []) (.get call "stage"))
                  ["edit" "edit" "edit" "test"])
    (self.assert-run-totals report)))

(defclass CacheCoverageTest [TimingFixture]
  (defn test_timing_reports_missing_cache_breakdowns_by_stage [self]
    (setv [report raw] (self.read-timing))
    (self.assert-run-totals report)
    (.assertNotIn self generated-prompt raw)
    (.assertNotIn self generated-reply raw)
    (.assertIn self "cache_usage_by_stage" report
               "The timing report must expose cache telemetry coverage by stage")
    (setv by-stage (get report "cache_usage_by_stage"))
    (.assertIsInstance self by-stage dict)
    (.assertEqual self (set by-stage) #{"edit" "test"})
    (for [[stage total missing] [["edit" 3 2] ["test" 1 0]]]
      (with [(.subTest self :stage stage)]
        (setv coverage (get by-stage stage))
        (.assertIsInstance self coverage dict)
        (.assertEqual self (.get coverage "total_calls") total)
        (.assertEqual self (.get coverage "calls_without_cache_usage") missing)))))
