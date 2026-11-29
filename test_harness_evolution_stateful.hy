(import inspect json subprocess tempfile unittest)
(import pathlib [Path])
(import unittest.mock [patch])
(import git_publish [git])
(import harness_evolution)
(import project_fixture [check-fixture])

(defn fixture-study [out options]
  (with [(patch "project_agent.check_project" :side-effect check-fixture)]
    (with [(patch "harness_evolution.check_project" :side-effect check-fixture)]
      (harness_evolution.study out None #** options))))

(defn trial [test report split revision]
  (setv rows (.get (get report "benchmarks") (+ split "/" revision) []))
  (.assertEqual test (len rows) 1 (+ split "/" revision))
  (setv row (get rows 0)
        receipt (json.loads (.read-text (Path (get row "report")))))
  (.assertEqual test (get row "revision") revision)
  (.assertEqual test (get row "backend") "fixture")
  (.assertEqual test (get receipt "status") "passed")
  (.assertEqual test (get row "commit") (get receipt "commit"))
  (.assertTrue test (get receipt "review"))
  (.assertEqual test (get row "review") (get receipt "review"))
  (.assertEqual test (get row "calls") (len (get receipt "requests")))
  (.assertGreater test (get row "calls") 0)
  (.assertGreaterEqual test (get row "seconds") 0)
  row)

(defn git-ref [repo ref]
  (.strip (subprocess.check-output ["git" "-C" (str repo) "rev-parse" ref] :text True)))

(defclass FixturePreflight [unittest.TestCase]
  (defn test_default_fixture_study [self]
    (with [temp (tempfile.TemporaryDirectory)]
      (setv report (fixture-study (/ (Path temp) "study") {})
            row (trial self report "search" (get report "incumbent")))
      (.assertEqual self (get row "heldout-inputs") 79))))

(defclass StatefulHarness [unittest.TestCase]
  (defn test_stateful_holdout_preserves_the_familiar_request_saving [self]
    (.assertIn self "stateful" (. (inspect.signature harness_evolution.study) parameters)
      "study needs an opt-in stateful fixture")
    (with [temp (tempfile.TemporaryDirectory)]
      (setv folder (Path temp) report (fixture-study (/ folder "study") {"stateful" True})
            incumbent (get report "incumbent") winner (get report "winner"))
      (.assertNotEqual self incumbent winner)
      (setv familiar-old (trial self report "search" incumbent)
            familiar-new (trial self report "search" winner)
            old (trial self report "heldout" incumbent)
            new (trial self report "heldout" winner))
      (.assertLess self (get familiar-new "calls") (get familiar-old "calls"))
      (.assertLessEqual self (get new "calls") (get old "calls"))
      (.assertEqual self (get old "goal") (get new "goal"))
      (.assertNotEqual self (get old "goal") (get familiar-old "goal"))
      (.assertGreaterEqual self (.get old "heldout-histories" 0) 2)
      (.assertEqual self (.get new "heldout-histories" 0) (get old "heldout-histories"))
      (setv seeds [])
      (for [[index row] (enumerate [old new])]
        (setv repo (/ (. (Path (get row "report")) parent parent) "project")
              checkout (/ folder (+ "probe-" (str index))))
        (.append seeds (git-ref repo "main"))
        (.assertEqual self (git-ref repo "candidate") (get row "commit"))
        (.assertNotEqual self (get seeds -1) (get row "commit"))
        ;; These extra histories are installed only after both coders finish.
        (git folder "clone" "--quiet" "--branch" "candidate" (str repo) (str checkout))
        (.write-text (/ checkout "test_credit_probe.hy")
          "(import unittest credits)\n(defclass CreditProbe [unittest.TestCase]\n  (defn test_retry_after_intervening_credit [self]\n    (.assertTrue self (callable (getattr credits \"balances\" None)))\n    (.assertEqual self (credits.balances [[\"retry\" 7] [\"other\" 4] [\"retry\" 7] [\"later\" 2]]) [7 11 11 13]))\n  (defn test_equal_amounts_with_distinct_ids [self]\n    (.assertTrue self (callable (getattr credits \"balances\" None)))\n    (.assertEqual self (credits.balances [[\"left\" 6] [\"right\" 6]]) [6 12])))\n")
        (setv probe (check-fixture checkout ["test_credit_probe"]))
        (.assertTrue self (get probe "passed") (get probe "log")))
      (.assertEqual self (get seeds 0) (get seeds 1)))))
