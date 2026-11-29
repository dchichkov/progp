(import os unittest)
(import importlib.util [find-spec])
(import pathlib [Path])
(import tempfile [TemporaryDirectory])
(import inference [standard])
(import project_agent project_fixture)

(defclass RequestReplayTests [unittest.TestCase]
  (defn test_exact_offline_replay [self]
    (.assertIsNotNone self (find-spec "request_replay") "The request cassette module is missing")
    (import request_replay)
    (.assertTrue self (callable (getattr request_replay "open_cassette" None)))
    (setv contract "Apply GUIDELINES.md and return a review."
          revised (+ contract " Use one sentence.")
          evidence {"goal" "Review a synthetic local change."}
          other-evidence {"goal" "Review a different synthetic local change."}
          expected '(review "Reusing lineage keeps the fork-point rule visible in one expression." 8)
          calls [])
    (.addCleanup self setattr project_agent "policy" project_agent.policy)
    (setv project_agent.policy (dict standard))
    (defn source [policy prompt]
      (.append calls prompt)
      (project_fixture.fixture policy prompt))
    (defn request [provider [stage "review"] [instruction contract] [facts evidence]]
      (project_agent.ask {:invoke provider :report {"requests" []}} stage instruction facts))
    (with [folder (TemporaryDirectory)]
      (setv path (/ (Path folder) "requests.sqlite3"))
      (.assertEqual self (request (request_replay.open-cassette path "record" source)) expected)
      (.assertEqual self (len calls) 1)
      (.assertIn self contract (get calls 0))
      (.assertTrue self (.is-file path))
      (.chmod path 0o444)
      (os.utime path #(1 1))
      (setv original (.read-bytes path) stamp (. (.stat path) st_mtime_ns)
            replay (request_replay.open-cassette path "replay" source))
      (.assertEqual self (request replay) expected)
      (for [[change stage instruction facts policy]
            [["prompt body" "review" contract other-evidence standard]
             ["contract" "review" revised evidence standard]
             ["model" "review" contract evidence (| standard {"model" "gpt-6-sol"})]
             ["stage" "edit" contract evidence standard]
             ["public policy" "review" contract evidence (| standard {"effort" "medium"})]
             ["tool schema" "review" contract evidence (| standard {"tools" [{"name" "inspect"}]})]]]
        (with [(.subTest self :change change)]
          (setv project_agent.policy (dict policy))
          (with [(.assertRaisesRegex self RuntimeError "(?i)replay miss")]
            (request replay stage instruction facts))))
      (.assertEqual self (len calls) 1 "Replay must never invoke the source provider")
      (.assertEqual self (.read-bytes path) original)
      (.assertEqual self (. (.stat path) st_mtime_ns) stamp))
    (setv project_agent.policy (dict standard))
    (.assertEqual self (request project_fixture.fixture "review" revised other-evidence) expected)))
