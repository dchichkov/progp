(import sqlite3 unittest)
(import contextlib [closing])
(import pathlib [Path])
(import tempfile [TemporaryDirectory])
(import audit [baseline-measurement-session record-baseline-measurement])

(defclass BodyError [RuntimeError]
  (defn add-note [self message] (raise (AssertionError "Custom method called."))))

(defclass OriginalError [unittest.TestCase]
  (defn test_host_keeps_the_body_error_after_a_lost_measurement [self]
    (with [tmp (TemporaryDirectory)]
      (setv store (/ (Path tmp) "timing.sqlite3") original (BodyError "body") caught None)
      (try
        (with [(baseline-measurement-session store)]
          (with [db (closing (sqlite3.connect store))]
            (.execute db "CREATE TRIGGER lose BEFORE INSERT ON baseline_measurements BEGIN SELECT RAISE(ABORT,'lost'); END"))
          (record-baseline-measurement ["generated-run"] 0.25)
          (raise original))
        (except [err Exception] (setv caught err)))
      (.assertIs self caught original)
      (.assertTrue self (any (gfor note (getattr caught "__notes__" []) (in "measurement" note)))))))
