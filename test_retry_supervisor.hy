(import unittest proc)
(import contextlib [closing])
(import prog_eval [read-prog])
(import prog_store [Space])
(import releases [open-store])

(defclass RetrySupervisorTests [unittest.TestCase]
  (defn run-trial [self failures limit expected-statuses]
    (setv load-supervisor (getattr proc "retry_supervisor" None))
    (.assertTrue self (callable load-supervisor)
      "proc.retry-supervisor must load the shipped checked supervisor")
    (setv candidate {"score" 8}
          calls []
          script (iter failures))
    (defn trial [value]
      (.append calls value)
      (when (next script True)
        (raise (ValueError "simulated trial failure")))
      value)
    (with [db (closing (open-store ":memory:"))]
      (setv space (Space db {"trial" trial})
            worker (.commit space (read-prog "(defprog score [candidate] (trial candidate))"))
            supervisor (proc.launch (load-supervisor) [worker [candidate] limit])
            observed (proc.observe supervisor))
      (.assertEqual self (.get observed "status") "done" (repr observed))
      (setv report (proc.result supervisor)))
    (.assertIsInstance self report dict)
    (setv attempts (.get report "attempts")
          child-ids []
          statuses [])
    (.assertIsInstance self attempts list)
    (for [attempt attempts]
      (.assertIsInstance self attempt dict)
      (setv child-id (.get attempt "id")
            status (.get attempt "status"))
      (.assertIsNotNone self child-id)
      (.append child-ids child-id)
      (.append statuses status)
      (when (= status "failed")
        (.assertIn self "simulated trial failure" (repr (.get attempt "error")))))
    (.assertEqual self statuses expected-statuses)
    (.assertEqual self (len (set child-ids)) (len expected-statuses))
    (.assertEqual self calls (* [candidate] (len expected-statuses)))
    #(report candidate))

  (defn test_retries_once_then_returns_the_successful_value [self]
    (setv #(report candidate) (.run-trial self [True False] 4 ["failed" "done"]))
    (.assertEqual self (.get report "status") "done")
    (.assertIs self (.get report "result") candidate))

  (defn test_always_failing_worker_stops_at_the_attempt_limit [self]
    (setv #(report candidate) (.run-trial self [] 3 ["failed" "failed" "failed"]))
    (.assertEqual self (.get report "status") "exhausted")))
