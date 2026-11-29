(import json os sys unittest)
(import contextlib [redirect-stdout])
(import io [StringIO])
(import pathlib [Path])
(import tempfile [TemporaryDirectory])
(import unittest.mock [patch])
(import audit)
(import git-publish [git])
(import project-agent :as agent)
(import project-ci [ci-workers])
(import project_fixture [check-fixture replay])

(setv goal "Drop repeated event IDs without changing first-seen order."
      old "(defn event-ids [ids] (list ids))"
      new "(defn event-ids [ids] (list (dict.fromkeys ids)))"
      acceptance "(import unittest)\n(import event_stream [event-ids])\n(defclass DuplicateDelivery [unittest.TestCase]\n  (defn test_redelivery [self]\n    (.assertEqual self (event-ids [\"b\" \"a\" \"b\" \"c\" \"a\"]) [\"b\" \"a\" \"c\"])))\n")

(defn pin [repo]
  (.mkdir repo)
  (git repo "init" "-qb" "main")
  (.write-text (/ repo "README.md") (+ "# Event stream\n" goal "\n"))
  (.write-text (/ repo "GUIDELINES.md") "Prefer a single ordering rule that handles redeliveries.\n")
  (.write-text (/ repo "event_stream.hy") (+ old "\n"))
  (.write-text (/ repo "test_event_stream.hy") "(import unittest)\n(import event_stream [event-ids])\n(defclass OrderedEvents [unittest.TestCase]\n  (defn test_distinct_deliveries [self]\n    (.assertEqual self (event-ids [\"b\" \"a\"]) [\"b\" \"a\"])))\n")
  (git repo "add" ".")
  (git repo "-c" "user.name=Fixture" "-c" "user.email=fixture@progp.test" "-c" "commit.gpgsign=false" "commit" "-qm" "Pin event stream and baseline test")
  (git repo "rev-parse" "HEAD"))

(defn timing [path]
  (setv output (StringIO))
  (with [_ (patch.object sys "argv" ["audit.hy" (str path) "--timing"]) _ (redirect-stdout output)]
    (audit.main))
  (json.loads (.getvalue output)))

(defn job [case tmp repo sha index workers]
  (setv out (/ tmp f"job-{index}") branch f"repair/events-{index}"
        reply (replay `(milestone ~goal ["event_stream.hy"] "Handle batches from multiple streams.")
                      `(acceptance "test_redelivery.hy" ~acceptance)
                      `(edits (replace "event_stream.hy" ~old ~new))
                      '(review "First insertion order retains the earliest delivery without sorting IDs." 9)))
  (with [_ (ci-workers workers)
         _ (patch.dict os.environ {"EVENT_OPERATOR_NOTE" f"unforwarded-private-note-{index}"})
         _ (patch "project_agent.check_project" :side-effect check-fixture)]
    (agent.experiment repo sha ["README.md"] goal reply out :branch branch :backend "injected" :actor "profiling-researcher@progp.test"))
  (.assertTrue case (.is-file (/ out "report.json")))
  (setv receipt (json.loads (.read-text (/ out "report.json"))))
  (.assertEqual case (.get receipt "status") "passed" (.get receipt "error"))
  (.assertEqual case (.get receipt "base") sha)
  (.assertEqual case (git repo "rev-parse" branch) (.get receipt "commit"))
  (.assertEqual case (git repo "rev-parse" (+ branch "^")) sha)
  (setv journal (/ out "activity.sqlite3"))
  (.assertTrue case (.is-file journal))
  (setv profile (timing journal))
  (.assertTrue case (.get profile "calls"))
  (setv checks (.get profile "checks" [])
        cycle (lfor c checks [(.get c "stage") (.get c "outcome")]))
  (.assertEqual case cycle [["baseline-ci" "pass"] ["reproduce" "red"] ["acceptance-ci" "pass"] ["regression-ci" "pass"]])
  (setv seconds (.get (get checks 0) "elapsed_seconds" 0))
  (.assertGreater case seconds 0)
  seconds)

(defclass FixturePreflight [unittest.TestCase]
  (defn test_ordinary_repair_without_measurement_scope [self]
    (with [folder (TemporaryDirectory)]
      (setv tmp (Path folder) repo (/ tmp "repo"))
      (job self tmp repo (pin repo) 0 1))))

(defclass SessionMeasurement [unittest.TestCase]
  (defn test_group_measured_baselines_across_private_jobs [self]
    (.assertTrue self (callable (getattr audit "baseline_measurement_session" None)) "Provide a host-owned baseline measurement scope for ordinary jobs")
    (with [folder (TemporaryDirectory)]
      (setv tmp (Path folder) repo (/ tmp "repo") sha (pin repo)
            session (/ tmp "measurement.sqlite3"))
      (with [_ (audit.baseline-measurement-session session)]
        (setv seconds (lfor [index workers] (enumerate [1 1 2]) (job self tmp repo sha index workers))))
      (.assertTrue self (.is-file session))
      (setv report (timing session))
      (.assertFalse self (.get report "calls"))
      (for [private [(str tmp) "unforwarded-private-note-" "EVENT_OPERATOR_NOTE" "profiling-researcher@progp.test" goal]]
        (.assertNotIn self private (json.dumps report)))
      (.assertIn self "baseline_comparisons" report)
      (setv groups (get report "baseline_comparisons"))
      (.assertEqual self (len groups) 2)
      (for [g groups]
        (for [field ["comparison_id" "check_count" "cumulative_seconds"]] (.assertIn self field g))
        (.assertTrue self (get g "comparison_id")))
      (.assertEqual self (len (set (lfor g groups (get g "comparison_id")))) 2)
      (setv totals (dfor g groups (get g "check_count") (get g "cumulative_seconds")))
      (.assertEqual self (sorted totals) [1 2])
      (.assertAlmostEqual self (get totals 2) (+ (get seconds 0) (get seconds 1)) :places 9)
      (.assertAlmostEqual self (get totals 1) (get seconds 2) :places 9))))
