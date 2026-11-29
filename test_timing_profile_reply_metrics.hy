(import tempfile unittest)
(import contextlib [closing])
(import pathlib [Path])
(import audit)

(defclass TimingReplyMetrics [unittest.TestCase]
  (defn test-timing-profile-reports-visible-reply-size-and-provider-tokens [self]
    (.assertTrue self (callable (getattr audit "timing_profile" None)))
    (setv source "(quote café雪)"
          byte-count (len (.encode source "utf-8"))
          cases [[{"source" source "usage" {"output_tokens" 17}} byte-count 17]
                 [{"source" "" "usage" {"output_tokens" 0}} 0 0]
                 [{"usage" {"output_tokens" 9}} None 9]
                 [{"source" "(list 1)" "usage" {"input_tokens" 23}} 8 None]])
    (.assertGreater self byte-count (len source))
    (with [directory (tempfile.TemporaryDirectory)]
      (setv path (/ (Path directory) "activity.sqlite3")
            replies (iter (lfor case cases (get case 0)))
            journal (audit.Journal (fn [policy prompt] (next replies)) path "fixture")
            expected-calls [])
      (for [[reply expected-bytes expected-tokens] cases]
        (setv result (journal {"model" "gpt-6.2-sol"} "Private prompt for the timing test"
                              :actor "project-coder" :stage "acceptance")
              call-id (get result "activity_id")
              recorded (audit.inspect-call path call-id))
        (.append expected-calls
          {"id" call-id "started_at" (get recorded "started_at")
           "actor" "project-coder" "stage" "acceptance" "status" "returned"
           "elapsed_seconds" (get recorded "seconds")
           "reply_bytes" expected-bytes "output_tokens" expected-tokens}))
      (setv check-start (audit.now))
      (with [db (closing (.connect journal))]
        (.execute db "CREATE TABLE project_checks (started_at TEXT, stage TEXT, module_count INTEGER, seconds REAL, outcome TEXT)")
        (setv check-id (. (.execute db "INSERT INTO project_checks VALUES (?,?,?,?,?)"
                                     [check-start "acceptance" 2 0.125 "passed"]) lastrowid)))
      (setv before (.read-bytes path)
            profile (audit.timing-profile path))
      (.assertEqual self (.read-bytes path) before "Timing inspection changed the journal")
      (.assertEqual self (set profile) #{"calls" "checks"})
      (.assertEqual self (get profile "checks")
        [{"id" check-id "started_at" check-start "stage" "acceptance"
          "module_count" 2 "elapsed_seconds" 0.125 "outcome" "passed"}])
      (setv calls (get profile "calls"))
      (.assertEqual self (len calls) (len expected-calls))
      (for [[actual expected] (zip calls expected-calls)]
        (with [(.subTest self :call-id (get expected "id"))]
          (.assertEqual self actual expected))))))

(when (= __name__ "__main__") (unittest.main))
