(import json os unittest)
(import pathlib [Path])
(import tempfile [TemporaryDirectory])
(import unittest.mock [patch])
(import identity [principal])
(import plan_submission [plan-scope])
(import project_agent)

(defclass PublishedCallBalance [unittest.TestCase]
  (defn test_live_mail_stage_saves_the_reserved_call_before_dispatch [self]
    (with [directory (TemporaryDirectory)
           environment (patch.dict os.environ {"XDG_STATE_HOME" directory})
           scope (plan-scope)]
      (setv out (Path directory) who (principal "recipient@progp.test" "fixture")
            seen [] notices []
            report {"identity" who.address "status" "running" "requests" []})
      (defn observe [event] (.append notices (get event "step")))
      (defn provider [policy prompt]
        (setv disk (json.loads (.read-text (/ out "report.json"))))
        (.append seen [(get disk "step") (get disk "budget" "plan-calls-left")])
        {"source" "(review \"Observed the budget at dispatch.\" 8)" "fixture" True})
      (project_agent.ask {:principal who :report report :progress-observer observe
                          :out out :invoke provider :confirm-tokens 100000}
                         "test" "Return the review form." {"goal" "Inspect balance" "mail" []})
      (.assertEqual self seen [["test" 31]] "Persist the post-reservation call balance at dispatch.")
      (.assertEqual self notices ["test"]))))
