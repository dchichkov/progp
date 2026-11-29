(import inspect sqlite3 unittest)
(import contextlib [closing])
(import pathlib [Path])
(import tempfile [TemporaryDirectory])
(import unittest.mock [patch])
(import audit)
(import test_baseline_measurement_session [goal job pin timing])

(setv prior-notes ["Existing diagnostic" "Existing recovery hint"])

(defn raise-body [original cause context origin]
  (try
    (raise context)
    (except [ValueError]
      (try
        (raise original :from cause)
        (except [err RuntimeError]
          (.append origin err.__traceback__)
          (raise))))))

(defn exercise [case tmp]
  (setv repo (/ tmp "repo") sha (pin repo)
        outer (/ tmp "outer.sqlite3") locked (/ tmp "private-locked-session.sqlite3")
        nested (/ tmp "nested.sqlite3") connect sqlite3.connect
        original (RuntimeError "private-body-diagnostic") cause (LookupError "body cause")
        context (ValueError "body context") origin [] caught None)
  (for [note prior-notes] (.add-note original note))
  (setv session (getattr audit "baseline_measurement_session" None))
  (.assertTrue case (callable session))
  (.assertEqual case (str (inspect.signature session)) "(path)")
  (defn bounded-connect [database #* args #** kwargs]
    (when (= (str database) (str locked))
      (setv (get kwargs "timeout") 0.05))
    (connect database #* args #** kwargs))
  (with [_ (session outer)]
    (try
      (with [_ (patch.object sqlite3 "connect" :new bounded-connect)
             _ (session locked)]
        (with [writer (closing (connect locked))]
          (.execute writer "BEGIN IMMEDIATE")
          ;; job uses the real fixture checker and asserts the published CI receipt.
          (job case tmp repo sha 0 1))
        (with [_ (session nested)]
          (setv nested-seconds (job case tmp repo sha 1 1)))
        (raise-body original cause context origin))
      (except [err Exception] (setv caught err)))
    (.assertIs case caught original)
    (setv outer-seconds (job case tmp repo sha 2 1)))
  (.assertIs case caught.__cause__ cause)
  (.assertIs case caught.__context__ context)
  (.assertTrue case caught.__suppress_context__)
  (.assertEqual case caught.args #("private-body-diagnostic"))
  (.assertEqual case (len origin) 1)
  (setv tb caught.__traceback__ leaf (get origin 0))
  (while (and (is-not tb None) (is-not tb leaf))
    (setv tb tb.tb_next))
  (.assertIs case tb leaf "The original body traceback must survive session exit.")
  (.assertEqual case (.get (timing locked) "baseline_comparisons" []) [])
  (for [[path seconds] [[nested nested-seconds] [outer outer-seconds]]]
    (setv groups (.get (timing path) "baseline_comparisons" []))
    (.assertEqual case (lfor g groups (get g "check_count")) [1])
    (.assertAlmostEqual case (get groups 0 "cumulative_seconds") seconds :places 9))
  [caught [(str tmp) locked.name sha goal "private-body-diagnostic"
           "EVENT_OPERATOR_NOTE" "unforwarded-private-note-0"
           "profiling-researcher@progp.test" "repair/events-0"]])

(defclass FixturePreflight [unittest.TestCase]
  (defn test_locked_repair_and_body_exception [self]
    (with [folder (TemporaryDirectory)]
      (exercise self (.resolve (Path folder))))))

(defclass ExceptionalMeasurementExit [unittest.TestCase]
  (defn test_original_exception_reports_lost_measurement [self]
    (with [folder (TemporaryDirectory)]
      (setv [caught private-values] (exercise self (.resolve (Path folder)))
            notes (getattr caught "__notes__" [])
            added (cut notes (len prior-notes) None))
      (.assertTrue self (= (cut notes 0 (len prior-notes)) prior-notes)
        "Session exit must preserve the existing exception notes in order.")
      (.assertTrue self
        (any (gfor note added :setv lower (.lower note)
          (and (or (in "measurement" lower) (in "timing" lower))
               (any (gfor word ["fail" "lost" "loss" "unable" "not" "missing" "drop"]
                 (in word lower))))))
        "The original exception reached the host without a note reporting the lost measurement.")
      (.assertFalse self
        (any (gfor note added value private-values (in value note)))
        "A measurement-loss note exposed a private fixture value."))))
