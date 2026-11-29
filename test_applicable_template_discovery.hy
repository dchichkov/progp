(import hy re subprocess unittest)
(import contextlib [contextmanager])
(import pathlib [Path])
(import tempfile [TemporaryDirectory])
(import unittest.mock [patch])
(import git_publish [git])
(import harness_evolution [repair-project])
(import project_agent [experiment])
(import project_fixture [check-fixture replay])
(import test_named_template_discovery [strategy strategy-goal replacement-source review witness-file assert-published])

(setv zero "00-zero.arti" duplicate "01-duplicate.arti")

(defn entries-in [prompt]
  (setv text (re.sub r"\\+\x22" "\"" (str prompt))
        pattern r"\(\s*edit-form\s+\x22[^\x22]+\.arti\x22\s+\(\s*template-edit\s+")
  (lfor m (re.finditer pattern text) (hy.read (cut text (.start m) None))))

(defn route-witness [target before]
  ;; Check the strategy decision at the baseline fixture's actual form path.
  (setv old (get (hy.read before) 3 2)
        source (+ "(import hy unittest)\n(import pathlib [Path])\n"
                  "(defclass Repair [unittest.TestCase]\n"
                  "  (defn test-route [self]\n"
                  "    (setv path (.with-name (Path __file__) " (hy.repr target) "))\n"
                  "    (self.assertNotEqual (get (hy.read (.read-text path)) 3 2) " (hy.repr old) ")))\n"))
  (hy.as-model `(acceptance ~witness-file ~source)))

(defn committed [repo revision]
  (subprocess.check-output ["git" "-C" (str repo) "cat-file" "-p" revision]))

(defn [contextmanager] run-editor [unique discover]
  (with [tmp (TemporaryDirectory)]
    (setv root (.resolve (Path tmp)) repo (/ root "repo") out (/ root "run")
          original (.read-text (/ (. (Path __file__) parent) "fixtures" "project-strategy-baseline.arti"))
          sources {zero (.replace original "(select!)" replacement-source)
                   duplicate (.replace original "(select!)" "(if (= (goal) \"decoy\") (select!) (select!))")}
          target (if unique strategy duplicate))
    (when unique (setv (get sources strategy) original))
    (repair-project repo "value.hy" "x")
    (for [[name source] (.items sources)]
      (.write-bytes (/ repo name) (.encode source))
      (git repo "add" "--" name))
    (git repo "-c" "commit.gpgsign=false" "commit" "-qm" "Install selected strategies")
    (setv paths (hy.models.List (map hy.models.String sources))
          plan (hy.as-model `(milestone ~strategy-goal ~paths "Review the repair."))
          before (get sources target) witness (route-witness target before)
          after (.replace before "(select!)" replacement-source)
          control (hy.as-model `(edits (replace ~target ~before ~after)))
          active (replay plan witness control review) history [] requests [] emitted [])
    (defn invoke [policy prompt]
      (nonlocal active)
      (when (= (len history) 2)
        (.append requests prompt)
        (when (and discover unique)
          (setv entries (entries-in prompt))
          ;; If guidance is absent or wrong, finish with the control so the
          ;; outer assertion reports the actual disclosure, not a retry error.
          (when (= (lfor entry entries (str (get entry 1))) [target])
            (setv entry (get entries 0)
                  active (replay plan witness (hy.as-model `(edits ~entry)) review))
            (for [[p q] history] (active p q))
            (.append emitted entry))))
      (.append history [policy prompt])
      (active policy prompt))
    (with [(patch "project_agent.check_project" :side-effect check-fixture)]
      (setv report (experiment repo "main" None strategy-goal invoke out :backend "fixture" :branch "candidate")))
    (yield [repo out target report sources requests emitted])))

(defclass FixturePreflight [unittest.TestCase]
  (defn test-ordinary-controls [self]
    (for [unique [True False]]
      (with [[repo out target report sources requests emitted] (run-editor unique False)]
        (self.assertEqual (len requests) 1 report)
        (assert-published self repo out target report)))))

(defclass ApplicableTemplateDiscovery [unittest.TestCase]
  (defn test-emit-the-disclosed-unique-edit [self]
    (with [[repo out target report sources requests emitted] (run-editor True True)]
      (self.assertEqual (len requests) 1 report)
      (setv entries (entries-in (get requests 0)))
      (self.assertEqual (lfor entry entries (str (get entry 1))) [strategy])
      (self.assertEqual (get entries 0 2 1) '(select!))
      (self.assertEqual emitted entries)
      (assert-published self repo out target report)
      (self.assertIn b"\ngpgsig " (committed repo "candidate"))
      (for [name [zero duplicate]]
        (self.assertEqual (committed repo (+ "candidate:" name)) (.encode (get sources name))))))

  (defn test-only-decoys [self]
    (with [[repo out target report sources requests emitted] (run-editor False True)]
      (self.assertEqual (len requests) 1 report)
      (self.assertEqual (entries-in (get requests 0)) [])
      (assert-published self repo out target report))))