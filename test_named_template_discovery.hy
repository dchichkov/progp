(import hashlib re unittest hy)
(import contextlib [contextmanager])
(import pathlib [Path])
(import tempfile [TemporaryDirectory])
(import unittest.mock [patch])
(import git_publish [git])
(import harness_evolution [familiar public-plan repair-project])
(import project_agent [experiment])
(import project_fixture [check-fixture replay])
(import repo_files [snapshot])

(setv strategy "project-strategy.arti"
      strategy-goal "Select the generated reading bounds plan from the strategy."
      replacement (hy.as-model `(select! (quote ~(public-plan "value.hy"))))
      replacement-source (.removeprefix (hy.repr replacement) "'")
      review '(review "The generated witness checks the selected repair." 8)
      witness-file "test_generated_repair.hy")

(defn advertised? [text]
  (and (re.search r"\(\s*template-edit\s+\(\s*select!\s*\)" text)
       (re.search r"\(\s*\?\s+[^()\s]+\s*\)" text)))

(defn strategy-witness []
  (+ "(import unittest hy)\n(import pathlib [Path])\n(import hy.models [Expression])\n"
     "(defn contains-form [tree wanted] (or (= tree wanted) (and (isinstance tree Expression) (any (gfor item tree (contains-form item wanted))))))\n"
     "(defclass Repair [unittest.TestCase] (defn test-route [self]\n"
     "  (setv tree (hy.read (.read-text (.with-name (Path __file__) \"project-strategy.arti\"))))\n"
     "  (self.assertTrue (contains-form tree '" replacement-source "))))\n"))

(defn [contextmanager] run-case [select-strategy discover]
  (with [tmp (TemporaryDirectory)]
    (setv root (.resolve (Path tmp)) repo (/ root "repo") out (/ root "run")
          original (.read-text (/ (. (Path __file__) parent) "fixtures" "project-strategy-baseline.arti"))
          target (if select-strategy strategy "value.hy")
          goal (if select-strategy strategy-goal familiar)
          plan (hy.as-model `(milestone ~goal [~target] "Review the generated repair."))
          source (if select-strategy (strategy-witness)
                   "(import unittest) (import value [reading]) (defclass Repair [unittest.TestCase] (defn test-bounds [self] (self.assertEqual (list (map reading [-1 4 12])) [0 4 10])))")
          witness (hy.as-model `(acceptance ~witness-file ~source))
          control (if select-strategy
                    (hy.as-model `(edits (replace ~strategy ~original ~(.replace original "(select!)" replacement-source 1))))
                    '(edits (replace "value.hy" "(defn reading [x] x)" "(defn reading [x] (max 0 (min 10 x)))")))
          named (hy.as-model `(edits (edit-form ~strategy (template-edit (select!) ~replacement))))
          ordinary (replay plan witness control review)
          candidate (when (and discover select-strategy) (replay plan witness named review))
          active ordinary calls 0 requests [] emitted [])
    (repair-project repo "value.hy" "x")
    (.write-text (/ repo strategy) original)
    (git repo "add" "--" strategy)
    (git repo "-c" "commit.gpgsign=false" "commit" "-qm" "Add the strategy to the generated repair project")
    (defn invoke [policy prompt]
      (nonlocal calls active)
      (+= calls 1)
      (when (and candidate (< calls 3)) (candidate policy prompt))
      (when (= calls 3)
        (setv text (.replace (str prompt) "\\n" " "))
        (.append requests text)
        (when (and candidate (advertised? text))
          (setv active candidate)
          (.append emitted named)))
      (active policy prompt))
    (with [(patch "project_agent.check_project" :side-effect check-fixture)]
      (setv report (experiment repo "main" None goal invoke out :backend "fixture" :branch "candidate")))
    (yield [repo out target report requests emitted])))

(defn assert-published [test repo out target report]
  (test.assertEqual (.get report "status") "passed" report)
  (test.assertTrue (get report "baseline" "passed"))
  (test.assertEqual (len (get report "attempts")) 1)
  (test.assertIn target (get report "changed_paths"))
  (test.assertIn witness-file (get report "changed_paths"))
  (test.assertEqual (get (snapshot repo "candidate") :commit) (get report "commit"))
  (test.assertEqual (.hexdigest (hashlib.sha256 (.read-bytes (/ out "change.patch"))))
                    (get report "patch_sha256")))

(defclass FixturePreflight [unittest.TestCase]
  (defn test-recorded-repairs-with-ordinary-replacements [self]
    (for [selected [True False]]
      (with [[repo out target report requests emitted] (run-case selected False)]
        (self.assertEqual (len requests) 1 report)
        (assert-published self repo out target report)))))

(defclass NamedTemplateDiscovery [unittest.TestCase]
  (defn test-ordinary_edit_request_discovers_path_free_template [self]
    (with [[repo out target report requests emitted] (run-case True True)]
      (self.assertEqual (len requests) 1 report)
      (self.assertTrue (bool (advertised? (get requests 0)))
        "The ordinary edit request must show (template-edit (select!) ...) and a named (? name) capture.")
      (self.assertEqual (len emitted) 1)
      (assert-published self repo out target report)))

  (defn test_unselected_strategy_does_not_advertise_template_edits [self]
    (with [[repo out target report requests emitted] (run-case False True)]
      (self.assertEqual (len requests) 1 report)
      (self.assertIsNone (re.search r"\(\s*template-edit\b" (get requests 0)))
      (assert-published self repo out target report))))
