(import unittest)
(import pathlib [Path])
(import tempfile [TemporaryDirectory])
(import audit)
(import audit [Journal inspect-call model-call transport-event])

(defclass ListCalls [unittest.TestCase]
  (defn test_discovers_attempt_ids_in_insertion_order [self]
    (defn synthetic [policy prompt]
      (if (= prompt "(turn synthetic-success)")
          (do
            (transport-event "synthetic.request" :step 1)
            (transport-event "synthetic.reply" :step 2)
            {"source" "(ok)"})
          {"error" "synthetic failure"}))
    (with [directory (TemporaryDirectory)]
      (setv path (/ (Path directory) "activity.sqlite3")
            empty-path (/ (Path directory) "empty.sqlite3")
            journal (Journal synthetic path "fixture"))
      (Journal synthetic empty-path "fixture")
      (setv prompt "(turn synthetic-success)"
            returned (model-call journal {} prompt "coder@test" "proposal")
            failed (model-call journal {} "(turn synthetic-failure)" "coder@test" "retry")
            returned-id (get returned "activity_id")
            failed-id (get failed "activity_id")
            call (inspect-call path returned-id))
      (.assertIsNotNone self call)
      (.assertEqual self (get call "input") prompt)
      (.assertEqual self (get call "status") "returned")
      (.assertEqual self (lfor event (get call "events") #((get event "kind") (get event "data")))
                    [#("synthetic.request" {"step" 1}) #("synthetic.reply" {"step" 2})])
      (setv failed-call (inspect-call path failed-id))
      (.assertIsNotNone self failed-call)
      (.assertEqual self (get failed-call "status") "failed")
      (setv list-calls (getattr audit "list_calls" None))
      (.assertTrue self (callable list-calls) "audit.list-calls must expose call ID discovery to Hy callers")
      (.assertEqual self (list-calls path) [returned-id failed-id])
      (.assertEqual self (list-calls empty-path) []))))

(when (= __name__ "__main__") (unittest.main))
