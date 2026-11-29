(import unittest)
(import audit [Journal inspect-call])
(import tempfile [TemporaryDirectory])
(import pathlib [Path])
(defclass ExperimentLabel [unittest.TestCase]
  (defn test-records-label [self]
    (with [folder (TemporaryDirectory)]
      (setv path (/ (Path folder) "activity.sqlite3")
            invoke (Journal (fn [p s] {"source" "(ok)"}) path "fixture")
            reply (invoke {"experiment" "fixture-audit"} "(turn)")
            call (inspect-call path (get reply "activity_id")))
      (.assertEqual self (.get (get call "policy") "experiment") "fixture-audit"))))
