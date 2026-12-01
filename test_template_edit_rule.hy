(import re unittest hy project_forms)
(import pathlib [Path])
(import tempfile [TemporaryDirectory])
(import unittest.mock [patch])
(import git_publish [git])
(import harness_evolution [repair-project])
(import project_agent [experiment])
(import project_fixture [check-fixture replay])
(import test_named_template_discovery [assert-published replacement review strategy strategy-goal witness-file])

(defn code [form]
  (.removeprefix (hy.repr form) "'"))

(defn flat [text]
  (setv slash (chr 92) dq (chr 34))
  (.join " " (.split (.replace (.replace (str text) (+ slash "n") " ") (+ slash dq) dq))))

(defn example-pattern []
  (+ r"\(\s*edit-form\s+" (re.escape (+ (chr 34) strategy (chr 34)))
     r"\s+\(\s*template-edit\s+\(\s*select!\s*\)"))

(defn assert-guided [test prompt]
  (setv text (flat prompt)
        path (.with-name (Path project_forms.__file__) "template-edit-rule.arti"))
  (test.assertRegex text r"\btemplate[-_]edit[-_]rule\b")
  (test.assertTrue (.is-file path) "The edit rule must be bundled as an .arti file.")
  (setv source (.read-text path)
        program (hy.read source)
        body (if (and (isinstance program hy.models.Expression)
                      (>= (len program) 4) (= (get program 0) 'defprog))
                 (get program -1) program))
  (when (and (isinstance body hy.models.Expression) (= (len body) 2) (= (get body 0) 'quote))
    (setv body (get body 1)))
  (setv shown (next (gfor form [(flat (code body)) (flat (code program)) (flat source)]
                           :if (and form (in form text)) form) None))
  (test.assertIsNotNone shown "The first edit prompt did not carry the bundled rule or its literal result.")
  (test.assertRegex shown r"\(\s*\?\s+[^()\s]+\s*\)")
  (test.assertRegex shown r"(?i)\b(?:exactly[- ](?:one|1|once)|unique(?:ness)?|(?:matches?|match-count|cardinality)\s+1)\b")
  (test.assertRegex text (example-pattern)))

(defn run-edit-case [test duplicate [check-prompt None]]
  (with [tmp (TemporaryDirectory)]
    (setv root (.resolve (Path tmp)) repo (/ root "repo") out (/ root "run")
          target '(dispatch "reading bounds" (select!))
          revised (hy.as-model `(dispatch "reading bounds" ~replacement))
          original (+ "(defprog reading-selection []\n  ;; Preserve the surrounding source.\n  '(routes "
                      (code target) "\n           " (code '(verify "value.hy"))
                      (if duplicate (+ "\n           " (code '(dispatch "spare" (select!)))) "")
                      "))\n")
          expected (.replace original (code target) (code revised) 1)
          inner-test (+ "(import unittest)\n(import pathlib [Path])\n"
                        "(defclass Repair [unittest.TestCase]\n"
                        "  (defn test_selected_source [self]\n"
                        "    (.assertEqual self (.read-text (.with-name (Path __file__) "
                        (code (hy.as-model strategy)) ")) " (code (hy.as-model expected)) ")))\n")
          witness (hy.as-model `(acceptance ~witness-file ~inner-test))
          plan (hy.as-model `(milestone ~strategy-goal [~strategy] "Review the selected route."))
          edit (if duplicate
                 (hy.as-model `(edits (replace ~strategy ~original ~expected)))
                 (hy.as-model `(edits (edit-form ~strategy
                    (template-edit (dispatch (? label) (select!)) (dispatch (? label) ~replacement))))))
          provider (replay plan witness edit review)
          calls 0 first-edit [] prompt-failures [])
    (repair-project repo "value.hy" "x")
    (.write-text (/ repo strategy) original)
    (git repo "add" "--" strategy)
    (git repo "-c" "commit.gpgsign=false" "commit" "-qm" "Add the selected route program")
    (defn invoke [policy prompt]
      (nonlocal calls)
      (+= calls 1)
      (when (= calls 3)
        (.append first-edit (str prompt))
        (when check-prompt
          (try (check-prompt (get first-edit 0))
               (except [failure AssertionError] (.append prompt-failures failure)))))
      (provider policy prompt))
    (with [(patch "project_agent.check_project" :side-effect check-fixture)]
      (setv report (experiment repo "main" None strategy-goal invoke out :backend "fixture" :branch "candidate")))
    ;; The recorded provider still submits the real edit on a red run. Report
    ;; the prompt mismatch as a unittest failure, not as a provider error.
    (when prompt-failures (raise (get prompt-failures 0)))
    (test.assertEqual (len first-edit) 1 report)
    (assert-published test repo out strategy report)))

(defclass FixturePreflight [unittest.TestCase]
  (defn test_recorded_edits_preserve_surrounding_source [self]
    (run-edit-case self False)
    (run-edit-case self True)))

(defclass TemplateEditRule [unittest.TestCase]
  (defn test_first_edit_turn_supplies_the_pinned_rule_and_selected_example [self]
    (run-edit-case self False (fn [prompt] (assert-guided self prompt))))

  (defn test_two_select_subtrees_do_not_get_the_unique_example [self]
    (run-edit-case self True (fn [prompt] (.assertNotRegex self (flat prompt) (example-pattern))))))

(when (= __name__ "__main__") (unittest.main))