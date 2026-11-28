(import io json sqlite3 unittest)
(import contextlib [closing])
(import pathlib [Path])
(import subprocess [CompletedProcess])
(import tempfile [TemporaryDirectory])
(import unittest.mock [patch])

(import activity)
(import audit [Journal inspect-call model-call transport-event])
(import runtime [sol-client])
(import subscription [subscription-client])

(defclass ModelActivity [unittest.TestCase]
  (defn setUp [self]
    (setv directory (TemporaryDirectory))
    (.addCleanup self directory.cleanup)
    (setv self.path (/ (Path directory.name) "activity.sqlite3")))

  (defn rows [self query]
    (with [db (closing (sqlite3.connect self.path))]
      (.fetchall (.execute db query))))

  (defn test-attempt-is-durable-before-inference-and-errors-survive [self]
    (defn failing [policy prompt]
      (.assertEqual self (.rows self "SELECT input,status FROM calls") [#(prompt "started")])
      (raise (RuntimeError "provider disconnected")))
    (with [error (.assertRaises self RuntimeError)]
      (model-call (Journal failing self.path "subscription") {"model" "test"}
                  "(turn reply)" "reviewer@test" "reply"))
    (setv failed-id error.exception.activity-id)
    (.assertEqual self (.rows self "SELECT id,status,actor,stage,error FROM calls")
                  [#(failed-id "failed" "reviewer@test" "reply" "RuntimeError: provider disconnected")])
    (setv retry (Journal (fn [p s] {"error" "rate limit"}) self.path "subscription")
          reply (model-call retry {} "(turn reply)" "reviewer@test" "reply"))
    (.assertNotEqual self (get reply "activity_id") failed-id)
    (.assertEqual self (get (.rows self "SELECT status,error FROM calls ORDER BY rowid") -1)
                  #("failed" "rate limit"))
    (.assertEqual self (& (. (.stat self.path) st-mode) 0o777) 0o600))

  (defn test-subscription-keeps-visible-text-on-protocol-failure [self]
    (setv usage {"input_tokens" 80 "cached_input_tokens" 40 "output_tokens" 10}
          first-message {"type" "agent_message" "text" " (first) \n"}
          second-message {"type" "agent_message" "text" "(second)"}
          events [{"type" "item.completed" "item" {"type" "reasoning" "text" "private-internals"}}
                  {"type" "item.completed" "item" first-message}
                  {"type" "item.completed" "item" second-message}
                  {"type" "turn.completed" "usage" usage}])
    (with [(patch "subscription.subprocess.run" :side-effect
                  [(CompletedProcess [] 0 "Logged in using ChatGPT" "")
                   (CompletedProcess [] 0 (.join "\n" (map json.dumps events)) "")])]
      (setv client (Journal (subscription-client) self.path "subscription")
            reply (model-call client {"model" "test" "effort" "low"} "prompt" "coder" "repair")))
    (.assertIn self "error" reply)
    (setv call (inspect-call self.path (get reply "activity_id"))
          stored (get call "response" "usage"))
    (.assertEqual self (get stored "input_tokens_details" "cached_tokens") 40)
    (.assertEqual self (get stored "output_tokens") 10)
    (.assertEqual self (lfor event (get call "events")
                             :if (= (get event "kind") "codex.item.completed")
                             (get event "data" "item"))
                  [{"type" "reasoning"} first-message second-message]))

  (defn test-api-options-usage-and-visible-output-exclude-auth [self]
    (setv response {"status" "completed" "id" "response-id" "model" "test" "usage" {"output_tokens" 2}
                    "output" [{"type" "reasoning" "summary" "private-internals"}
                              {"type" "message" "content" [{"type" "output_text" "text" " (ok) \n"}]}]}
          policy {"model" "test" "tier" "default" "effort" "low" "cache_key" "test"
                  "unrelated" "private-internals"})
    (with [http (patch "runtime.urlopen" :return-value (io.BytesIO (.encode (json.dumps response))))]
      (setv client (Journal (sol-client "private-credential") self.path "api")
            reply (model-call client policy "(turn test)" "coder" "repair")))
    (.assertEqual self (.get-header (get http.call-args.args 0) "Authorization") "Bearer private-credential")
    (.assertEqual self (get reply "source") "(ok)")
    (setv call (inspect-call self.path (get reply "activity_id"))
          events (get call "events"))
    (.assertEqual self (get call "response" "usage") {"output_tokens" 2})
    (.assertEqual self (get events 0 "data" "max_output_tokens") 1024)
    (.assertEqual self (get events -1 "data" "text") " (ok) \n")
    (.assertNotIn self "private-credential" (json.dumps call))
    (.assertNotIn self "private-internals" (json.dumps call)))

  (defn test-python-and-hy-share-the-active-call [self]
    (defn interrupted [policy prompt]
      (activity.transport-event "inner")
      (raise (KeyboardInterrupt)))
    (defn outer [policy prompt]
      (transport-event "before")
      (with [error (.assertRaises self KeyboardInterrupt)]
        (model-call (activity.Journal interrupted self.path "fixture") policy "inner" "reviewer" "reply"))
      (setv inner (inspect-call self.path error.exception.activity-id))
      (.assertEqual self (get inner "status") "interrupted")
      (.assertEqual self (lfor event (get inner "events") (get event "kind")) ["inner"])
      (activity.transport-event "after")
      {"source" "(ok)"})
    (setv reply (activity.model-call (Journal outer self.path "fixture") {} "outer" "coder" "repair")
          call (inspect-call self.path (get reply "activity_id")))
    (.assertEqual self (get call "actor") "coder")
    (.assertEqual self (lfor event (get call "events") (get event "kind")) ["before" "after"])
    (.assertIsNone self (inspect-call self.path "missing"))))

(when (= __name__ "__main__") (unittest.main))
