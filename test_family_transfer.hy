(import io json os sqlite3 sys unittest)
(import contextlib [redirect-stdout redirect-stderr])
(import pathlib [Path])
(import tempfile [TemporaryDirectory])
(import unittest.mock [patch])
(import harness_evolution project_trials)
(import project_fixture [check-fixture])

(defn evolution-cli [case args]
  (setv output (io.StringIO) code None)
  (with [_ (redirect-stdout output)
         _ (redirect-stderr output)
         _ (patch.object sys "argv" (+ ["harness_evolution.hy"] args))]
    (try (harness_evolution.main)
      (except [error SystemExit] (setv code error.code))
      (except [error RuntimeError]
        (.fail case (+ "Local evolution fixture failed: " (str error) "\n" (.getvalue output))))))
  (.assertIn case code [None 0] (.getvalue output))
  (.getvalue output))

(defn checked-store [case root]
  (setv args ["--out" (str (/ root "evolution"))])
  (when (in "--fixture" (evolution-cli case ["--help"])) (.append args "--fixture"))
  (setv output (evolution-cli case args))
  (for [origin (sorted (.rglob root "report.json"))]
    (setv report (json.loads (.read-text origin)))
    (when (and (in "incumbent" report) (in "winner" report))
      (for [candidate (sorted (.iterdir origin.parent))]
        (when (.is-file candidate)
          (with [stream (.open candidate "rb")] (setv header (.read stream 16)))
          (when (= header b"SQLite format 3\x00")
            (try
              (setv [pins provenance] (project_trials.read-strategies candidate))
              (.assertNotEqual case (. (get pins "incumbent") id) (. (get pins "winner") id))
              (return candidate)
              (except [error [ValueError KeyError sqlite3.Error]] None)))))))
  (.fail case (+ "No store with two distinct checked developers was produced.\n" output)))

(defn run-trials [store out lose-on-intervals]
  (setv providers [])
  (for [task (project_trials.tasks) role project_trials.roles]
    (setv repair (dict task) name (get task "name"))
    ;; Keep the real public and independent suites; each defective repair passes
    ;; the public contract but fails on a specific independent input.
    (cond
      (and (= name "event-dedup") (= role "incumbent"))
        (+= (get repair "after") "\n(setv correct-unique-events unique-events)\n(defn unique-events [ids] (if (= ids [-7]) [] (correct-unique-events ids)))")
      (and lose-on-intervals (= name "interval-coalescing") (= role "winner"))
        (+= (get repair "after") "\n(setv correct-coalesce coalesce)\n(defn coalesce [intervals] (if (= intervals [#(-9 -4)]) [] (correct-coalesce intervals)))"))
    (.append providers (project_trials.fixture-model repair)))
  (setv queue (iter providers))
  (project_trials.study store out 1 (fn [] (next queue))))

(defn checked-row [case report family role status]
  (setv rows (lfor row (get report "trials") :if (and (= (get row "task") family) (= (get row "role") role)) row))
  (.assertEqual case (len rows) 1)
  (setv row (get rows 0) result (.get row "holdout"))
  (.assertEqual case (.get row "status") status (str row))
  (.assertTrue case (.get row "commit"))
  (.assertEqual case (.get row "revision") (get report "strategies" role "id"))
  (.assertIsInstance case result dict)
  (.assertEqual case (.get result "tests") 2)
  (.assertEqual case (.get result "passed") (= status "passed"))
  (.assertGreater case (get row "serial_requests") 0)
  row)

(defn family-fold [case report family]
  (.assertIn case "transfer" report "The public study must report family-disjoint transfer after independent verification.")
  (.assertIsInstance case (get report "transfer") dict)
  (setv folds (.get (get report "transfer") "folds"))
  (.assertIsInstance case folds dict)
  (.assertIn case family folds)
  (get folds family))

(defn held-out-counts [case fold side failures requests]
  (setv summary (.get (.get fold "held_out" {}) side))
  (.assertIsInstance case summary dict)
  (.assertEqual case (.get summary "independent_failures") failures)
  (.assertEqual case (.get summary "paired_serial_requests") requests))

(defclass FamilyTransfer [unittest.TestCase]
  (defn test-nominate-without-seeing-the-held-out-family [self]
    (with [scratch (TemporaryDirectory)]
      (setv root (.resolve (Path scratch)) dedup "event-dedup" intervals "interval-coalescing")
      ;; All checker entry points run the real inner unittest cases, without
      ;; trying to install another OS sandbox inside this test's sandbox.
      (with [_ (patch.dict os.environ {"XDG_STATE_HOME" (str (/ root "state"))
                                       "GIT_CONFIG_GLOBAL" (str (/ root "empty-git-config"))
                                       "GIT_CONFIG_NOSYSTEM" "1"})
             _ (patch.dict project_trials.policy {})
             _ (patch "project_ci.check_project" :side-effect check-fixture)
             _ (patch "project_agent.check_project" :side-effect check-fixture)
             _ (patch "harness_evolution.check_project" :side-effect check-fixture :create True)
             _ (patch "project_trials.check_project" :side-effect check-fixture)]
        (setv store (checked-store self root)
              losing (run-trials store (/ root "losing") True)
              dedup-incumbent (checked-row self losing dedup "incumbent" "holdout-failed")
              dedup-winner (checked-row self losing dedup "winner" "passed"))
        (checked-row self losing intervals "incumbent" "passed")
        (checked-row self losing intervals "winner" "holdout-failed")
        (setv loss-fold (family-fold self losing intervals)
              winner-id (get losing "strategies" "winner" "id"))
        (.assertEqual self (.get loss-fold "calibration_families") [dedup])
        (.assertEqual self (.get loss-fold "nominee") "winner")
        (.assertEqual self (.get loss-fold "nominee_revision") winner-id)
        (.assertEqual self (.get loss-fold "outcome") "loss")
        (.assertEqual self (.get loss-fold "joint_passes") 0)
        (held-out-counts self loss-fold "nominee" 1 0)
        (held-out-counts self loss-fold "incumbent" 0 0)

        ;; Change only the winner's intervals repair. The calibration evidence
        ;; stays fixed, even though the nominee's held-out result changes.
        (setv tying (run-trials store (/ root "tying") False))
        (for [before [dedup-incumbent dedup-winner]]
          (setv after (checked-row self tying dedup (get before "role") (get before "status")))
          (for [key ["base" "revision" "status" "serial_requests"]]
            (.assertEqual self (get before key) (get after key) key)))
        (setv nominee-row (checked-row self tying intervals "winner" "passed")
              incumbent-row (checked-row self tying intervals "incumbent" "passed")
              calls (get incumbent-row "serial_requests")
              tie-fold (family-fold self tying intervals))
        (.assertEqual self (get nominee-row "serial_requests") calls)
        (.assertEqual self (.get tie-fold "calibration_families") [dedup])
        (.assertEqual self (.get tie-fold "nominee") "winner")
        (.assertEqual self (.get tie-fold "nominee_revision") winner-id)
        (.assertEqual self (.get tie-fold "outcome") "tie")
        (.assertEqual self (.get tie-fold "joint_passes") 1)
        (held-out-counts self tie-fold "nominee" 0 calls)
        (held-out-counts self tie-fold "incumbent" 0 calls)

        ;; Reversing the fold makes the tied intervals pair the calibration set.
        (setv reverse-fold (family-fold self tying dedup))
        (.assertEqual self (.get reverse-fold "calibration_families") [intervals])
        (.assertEqual self (.get reverse-fold "nominee") "incumbent")
        (.assertEqual self (.get reverse-fold "nominee_revision") (get tying "strategies" "incumbent" "id"))))))