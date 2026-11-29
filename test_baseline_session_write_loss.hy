(import sqlite3 unittest)
(import contextlib [closing])
(import pathlib [Path])
(import tempfile [TemporaryDirectory])
(import unittest.mock [patch])
(import audit)
(import test_baseline_measurement_session [pin job timing])

(defn locked-job [case tmp repo sha session]
  ;; Keep the real writer and lock. Shorten only this database's busy timeout.
  (setv connect sqlite3.connect)
  (defn bounded-connect [database #* args #** kwargs]
    (when (= (str database) (str session))
      (setv (get kwargs "timeout") 0.05))
    (connect database #* args #** kwargs))
  (setv body-complete False notice None)
  (with [_ (patch.object sqlite3 "connect" :new bounded-connect)]
    (try
      (with [_ (audit.baseline-measurement-session session)]
        (with [writer (closing (connect session))]
          (.execute writer "BEGIN IMMEDIATE")
          ;; job checks publication, the passing receipt and the exact CI cycle.
          (job case tmp repo sha 0 1))
        (setv body-complete True))
      (except [err Exception]
        (when (not body-complete) (raise))
        (setv notice err))))
  notice)

(defn calls [tmp index]
  (setv profile (timing (/ tmp f"job-{index}" "activity.sqlite3")))
  (lfor call (get profile "calls") [(get call "stage") (get call "status")]))

(defclass FixturePreflight [unittest.TestCase]
  (defn test_locked_session_allows_ordinary_repair [self]
    (with [folder (TemporaryDirectory)]
      (setv tmp (.resolve (Path folder)) repo (/ tmp "repo"))
      (locked-job self tmp repo (pin repo) (/ tmp "locked.sqlite3"))
      (.assertTrue self (calls tmp 0)))))

(defclass SessionWriteLoss [unittest.TestCase]
  (defn test_only_inner_host_is_notified_of_missing_measurement [self]
    (with [folder (TemporaryDirectory)]
      (setv tmp (.resolve (Path folder)) repo (/ tmp "repo") sha (pin repo)
            outer (/ tmp "outer.sqlite3") inner (/ tmp "inner.sqlite3"))
      (with [_ (audit.baseline-measurement-session outer)]
        (setv notice (locked-job self tmp repo sha inner)
              seconds (job self tmp repo sha 1 1)))
      (.assertEqual self (calls tmp 0) (calls tmp 1))
      (.assertEqual self (.get (timing inner) "baseline_comparisons" []) [])
      (setv groups (.get (timing outer) "baseline_comparisons" []))
      (.assertEqual self (lfor g groups (get g "check_count")) [1])
      (.assertAlmostEqual self (get groups 0 "cumulative_seconds") seconds :places 9)
      (.assertIsNotNone self notice "The locked session exited normally despite losing its passing baseline measurement."))))
