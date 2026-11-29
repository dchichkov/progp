(import json sys unittest)
(import contextlib [redirect-stdout])
(import io [StringIO])
(import pathlib [Path])
(import tempfile [TemporaryDirectory])
(import unittest.mock [patch])
(import audit)
(import git-publish [git])
(import project-agent :as agent)
(import project-ci :as ci)
(import project_fixture [check-fixture])

(setv suite ["test_inner_baseline"]
      expected-cycle [["baseline-ci" "pass"] ["acceptance-ci" "red"]
                      ["acceptance-ci" "pass"] ["regression-ci" "pass"]])

(defn timing [journal-path]
  (setv output (StringIO))
  (with [_ (patch.object sys "argv" ["audit.hy" (str journal-path) "--timing"])
         _ (redirect-stdout output)]
    (audit.main))
  (json.loads (.getvalue output)))

(defn sample [case worker-counts]
  (with [folder (TemporaryDirectory)]
    (setv tmp (Path folder) repo (/ tmp "repo") path (/ tmp "activity.sqlite3"))
    (.mkdir repo)
    (git repo "init" "-qb" "main")
    (.write-text (/ repo "fixture_value.py") "value = 'old'\n")
    (.write-text (/ repo "test_inner_baseline.py")
      "import unittest\nfrom fixture_value import value\n\nclass Baseline(unittest.TestCase):\n    def test_value_has_three_characters(self):\n        self.assertEqual(len(value), 3)\n")
    (git repo "add" ".")
    (git repo "-c" "user.name=Fixture" "-c" "user.email=fixture@progp.test"
         "-c" "commit.gpgsign=false" "commit" "-qm" "Pin generated fixture")
    (setv sha (git repo "rev-parse" "HEAD"))
    (with [_ (patch "project_agent.check_project" :side-effect check-fixture)]
      (for [[index workers] (enumerate worker-counts)]
        (setv checkout (/ tmp f"checkout-{index}"))
        (git tmp "clone" "-q" (str repo) (str checkout))
        (git checkout "checkout" "-q" "--detach" sha)
        (.assertEqual case (git checkout "status" "--porcelain" "--untracked-files=all" "--ignored=matching") "")
        (setv run {:checkout checkout :snapshot {:root repo :commit sha}
                   :invoke (audit.Journal None path "baseline-comparison-fixture")
                   :report {"base" sha "requests" []}})
        (with [_ (ci.ci-workers workers)]
          (setv baseline (agent.run-check run "baseline-ci" suite))
          (.assertTrue case (get baseline "passed") (.get baseline "log"))
          (.assertEqual case (get baseline "tests") 1)
          (.write-text (/ checkout "test_inner_acceptance.py")
            "import unittest\nfrom fixture_value import value\n\nclass Acceptance(unittest.TestCase):\n    def test_new_value(self):\n        self.assertEqual(value, 'new')\n")
          (setv acceptance ["test_inner_acceptance"]
                red (agent.run-check run "acceptance-ci" acceptance))
          (.assertTrue case (get red "failed") (.get red "log"))
          (.write-text (/ checkout "fixture_value.py") "value = 'new'\n")
          (for [[stage modules] [["acceptance-ci" acceptance] ["regression-ci" suite]]]
            (setv result (agent.run-check run stage modules))
            (.assertTrue case (get result "passed") (.get result "log"))
            (.assertEqual case (get result "tests") 1)))))
    (setv report (timing path))
    (.assertIn case "checks" report)
    (.assertEqual case
      (lfor row (get report "checks") [(get row "stage") (get row "outcome")])
      (* expected-cycle (len worker-counts)))
    report))

(defclass FixturePreflight [unittest.TestCase]
  (defn test_pinned_checkout_and_candidate_checks [self]
    (sample self [1])))

(defclass BaselineComparison [unittest.TestCase]
  (defn test_timing_groups_only_comparable_baselines [self]
    (setv report (sample self [1 1 2]))
    (.assertIn self "baseline_comparisons" report
      "--timing must report comparable host-verified baseline work")
    (setv groups (get report "baseline_comparisons"))
    (.assertEqual self (len groups) 2)
    (for [group groups]
      (.assertIn self "comparison_id" group)
      (.assertIsInstance self (get group "comparison_id") str)
      (.assertTrue self (get group "comparison_id"))
      (.assertIn self "check_count" group)
      (.assertIn self "cumulative_seconds" group))
    (setv [different matching] (sorted groups :key (fn [group] (get group "check_count"))))
    (.assertNotEqual self (get different "comparison_id") (get matching "comparison_id"))
    (.assertEqual self [(get different "check_count") (get matching "check_count")] [1 2])
    (setv [first-run second-run different-workers]
      (lfor row (get report "checks") :if (= (get row "stage") "baseline-ci")
        (get row "elapsed_seconds")))
    (.assertAlmostEqual self (get matching "cumulative_seconds") (+ first-run second-run) :places 6)
    (.assertAlmostEqual self (get different "cumulative_seconds") different-workers :places 6)))
