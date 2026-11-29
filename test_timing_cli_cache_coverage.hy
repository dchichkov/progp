(import json subprocess tempfile unittest)
(import contextlib [closing])
(import pathlib [Path])
(import audit)

(defn timing-report [test]
  (with [directory (tempfile.TemporaryDirectory)]
    (setv path (/ (Path directory) "activity.sqlite3")
          usages [{"input_tokens" 100 "cached_input_tokens" 80}
                  {"input_tokens" 50 "input_tokens_details" {"cached_tokens" 0}}
                  {"input_tokens" 200}]
          replies (iter (lfor usage usages {"source" "(quote generated)" "usage" usage}))
          journal (audit.Journal (fn [policy prompt] (next replies)) path "fixture")
          expected-calls [])
    (for [usage usages]
      (setv reply (journal {"model" "gpt-6.2-sol"} "Generated cache comparison prompt"
                           :actor "project-coder" :stage "acceptance")
            call-id (get reply "activity_id")
            recorded (audit.inspect-call path call-id))
      (.assertEqual test (get (get recorded "response") "usage") usage)
      (.append expected-calls [call-id (get recorded "seconds")]))
    (with [db (closing (.connect journal))]
      (.execute db "CREATE TABLE project_checks (started_at TEXT, stage TEXT, module_count INTEGER, seconds REAL, outcome TEXT)")
      (.execute db "INSERT INTO project_checks VALUES (?,?,?,?,?)"
                   [(audit.now) "acceptance" 2 0.125 "passed"]))
    (setv script (.resolve (Path audit.__file__))
          result (subprocess.run ["hy" (str script) (str path) "--timing"]
                                 :capture_output True :text True :timeout 30))
    (.assertEqual test result.returncode 0 result.stderr)
    (setv report (json.loads result.stdout))
    (.assertIn test "calls" report)
    (.assertIn test "checks" report)
    (.assertEqual test
      (lfor call (get report "calls") [(get call "id") (get call "elapsed_seconds")])
      expected-calls)
    (.assertEqual test
      (lfor check (get report "checks") (get check "elapsed_seconds"))
      [0.125])
    report))

(defclass FixturePreflight [unittest.TestCase]
  (defn test-generated-journal-is-readable-by-timing-cli [self]
    (timing-report self)))

(defclass TimingCliCacheCoverage [unittest.TestCase]
  (defn test-zero-cache-counts-as-reported-but-missing-breakdown-does-not [self]
    (setv report (timing-report self))
    (.assertIn self "cache_usage" report "Timing output must show cache totals and reporting coverage")
    (setv cache (get report "cache_usage"))
    (.assertIsInstance self cache dict)
    (for [[key expected] [["cached_input_tokens" 80]
                         ["uncached_input_tokens" 70]
                         ["calls_with_cache_usage" 2]
                         ["total_calls" 3]]]
      (with [(.subTest self :metric key)]
        (.assertEqual self (.get cache key) expected)))))

(when (= __name__ "__main__") (unittest.main))
