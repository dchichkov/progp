(import json unittest)
(import pathlib [Path])
(import tempfile [TemporaryDirectory])
(import audit [Journal disposition model-call transport-event])
(import project_agent [choose-milestone policy])
(import project_forms [milestone read-response])

(defclass InspectActivityTest [unittest.TestCase]
  (defn test_planner_receives_only_recent_project_activity [self]
    (setv files ["project_agent.hy" "audit.hy"]
          proposal "(milestone \"Filter planner activity.\" [\"project_agent.hy\" \"audit.hy\"] \"Document the receipt.\")"
          prompts [] rows [])
    (defn backend [_ prompt]
      (when (= prompt "PRIVATE_SEED_INPUT")
        (transport-event "fixture.message" :text "PRIVATE_EVENT_TEXT")
        (return {"source" "PRIVATE_SEED_SOURCE" "subscription" True}))
      (.append prompts prompt)
      (if (= (len prompts) 1)
          (do (.assertIn self "(inspect-activity)" prompt)
              {"source" "(inspect-activity)" "subscription" True})
          {"source" proposal "subscription" True}))
    (with [folder (TemporaryDirectory)]
      (setv journal (Journal backend (/ (Path folder) "activity.sqlite3") "fixture")
            requests [])
      (for [i (range 10)]
        (setv stage (if (% i 2) "edit" "test")
              decision (if (% i 2) "parsed" "rejected")
              reply (model-call journal policy "PRIVATE_SEED_INPUT" "project-coder" stage))
        (disposition journal reply decision)
        (.append rows {"id" (get reply "activity_id") "stage" stage "status" "returned" "decision" decision})
        (model-call journal policy "PRIVATE_SEED_INPUT" "project-reviewer" "review"))
      (try
        (setv plan (choose-milestone {:invoke journal :report {"requests" requests}}
                     {"goal" "Filter planner activity." "documents" {}} files))
        (except [error [ValueError RuntimeError]]
          (.fail self (+ "Planner did not accept (inspect-activity): " (str error)))))
      (.assertEqual self (len prompts) 2)
      (.assertEqual self plan (milestone (read-response proposal) files))
      (.append rows {"id" (get requests 0 "activity_id") "stage" "plan" "status" "returned" "decision" "parsed"})
      (setv followup (get prompts 1)
            payload (json.loads (get (.split followup "\n" 2) 2))
            receipts (lfor value (.values payload)
                       :if (and (isinstance value list) (any (gfor row value (isinstance row dict))))
                       value))
      (.assertEqual self receipts [(cut rows -8 None)])
      (for [secret ["PRIVATE_SEED_INPUT" "PRIVATE_SEED_SOURCE" "PRIVATE_EVENT_TEXT"]]
        (.assertNotIn self secret followup)))))
