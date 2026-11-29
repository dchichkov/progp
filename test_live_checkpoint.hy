"""Public API tests for durable live checkpoints."""
(import os unittest)
(import contextlib [closing])
(import copy [deepcopy])
(import tempfile [TemporaryDirectory])
(import live_checkpoint [Checkpoints])
(import prog_eval [compile-prog read-prog])
(import prog_store [Space])
(import releases [open-store])

(defn committed-id [space source]
  (setv revision (.commit space (read-prog source)))
  revision.id)

(defclass LiveCheckpointTests [unittest.TestCase]
  (defn test-detached-snapshots-and-checked-read [self]
    (with [db (closing (open-store ":memory:"))]
      (setv space (Space db {})
            revision (committed-id space "(defprog work [x] x)")
            checkpoints (Checkpoints db)
            payload {"version" 1 "name" "work" "args" [{"items" [7]}]
                     "site" "after-emit" "fuel" 23}
            effects [{"op" "emit" "args" ["original"]}]
            contract {"expected" ["one emission"]}
            fields ["checkpoint" "effects" "contract"]
            expected (deepcopy [payload effects contract])
            ident (.save checkpoints revision payload effects contract))
      (.assertIsInstance self ident str)
      (.append (get (get (get payload "args") 0) "items") 99)
      (.append (get (get effects 0) "args") "changed by caller")
      (.append (get contract "expected") "changed by caller")
      (setv snapshot (.inspect checkpoints ident))
      (.assertEqual self (lfor key fields (get snapshot key)) expected)
      (.clear (get (get (get (get snapshot "checkpoint") "args") 0) "items"))
      (.clear (get (get (get snapshot "effects") 0) "args"))
      (.clear (get (get snapshot "contract") "expected"))
      (setv fresh (.inspect checkpoints ident))
      (.assertEqual self (lfor key fields (get fresh key)) expected)

      (setv reader (compile-prog '(defprog lookup [id] (inspect id)) (.operations checkpoints)))
      (.assertEqual self (reader ident) fresh)
      (with [(.assertRaisesRegex self ValueError "Unknown checkpoint")]
        (reader "missing"))))

  (defn test_reopen_retains_failed_evidence_and_only_one_connection_claims [self]
    (with [directory (TemporaryDirectory)]
      (setv path (os.path.join directory "checkpoints.sqlite3")
            payload {"version" 1 "name" "work" "args" [7] "site" "before-return" "fuel" 11}
            contract {"expected" [7]}
            evidence {"passed" False "ok" False "details" {"observed" [0]}}
            expected-evidence (deepcopy evidence))
      (with [db (closing (open-store path))]
        (setv space (Space db {})
              revision (committed-id space "(defprog work [x] x)")
              candidate (committed-id space "(defprog work [x] 0)")
              checkpoints (Checkpoints db)
              failed-id (.save checkpoints revision payload [] contract)
              claim-payload (deepcopy payload))
        (setv (get claim-payload "args") [8]
              claim-id (.save checkpoints revision claim-payload [] contract))
        (.assertNotEqual self failed-id claim-id)
        (.assertEqual self (get (.inspect checkpoints failed-id) "candidates") [])
        (.record checkpoints failed-id candidate evidence)
        (.append (get (get evidence "details") "observed") 99)
        (setv recorded (.inspect checkpoints failed-id))
        (.assertEqual self (get recorded "candidates")
          [{"candidate_id" candidate "evidence" expected-evidence}]))

      (with [db-a (closing (open-store path)) db-b (closing (open-store path))]
        (setv a (Checkpoints db-a) b (Checkpoints db-b))
        (.assertEqual self (.inspect a failed-id) recorded)
        (setv before (.inspect b claim-id))
        (.assertEqual self (get before "checkpoint") claim-payload)
        (.claim a claim-id)
        (.assertTrue self (get (.inspect b claim-id) "spent"))
        (with [(.assertRaisesRegex self ValueError "spent")] (.claim b claim-id)))

      (with [db (closing (open-store path))]
        (setv reopened (Checkpoints db))
        (with [(.assertRaisesRegex self ValueError "spent")] (.claim reopened claim-id))
        (.assertEqual self (.inspect reopened failed-id) recorded)))))

(when (= __name__ "__main__")
  (unittest.main))
