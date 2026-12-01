(import hy json os.path re subprocess unittest project_agent)
(import pathlib [Path])
(import tempfile [TemporaryDirectory])
(import unittest.mock [patch])
(import project_fixture [check-fixture])

(setv feature "prefix_fixture_feature.py"
      regression "test_prefix_fixture_regression.hy"
      witness "test_prefix_fixture_witness.hy"
      old "    return 1"
      new "    return 22"
      document "# Fixture backlog\n- Repair the résumé value.\n"
      original (+ "def value():\n" old "\n\ndef stable():\n    return 7\n")
      branch "verified-prefix-fixture")

(defn inner-test [function expected]
  (+ "(import unittest)\n(import pathlib [Path])\n(import runpy [run-path])\n"
     "(defclass Behavior [unittest.TestCase]\n"
     "  (defn test_value [self]\n"
     "    (setv values (run-path (str (.with-name (Path __file__) " (json.dumps feature) "))))\n"
     "    (self.assertEqual ((get values " (json.dumps function) ")) " (str expected) ")))\n"))

(defn git-output [root #* args]
  (.decode (subprocess.check-output ["git" "-C" (str root) #* args]) "utf-8"))

(defn common-bytes [strings]
  (len (os.path.commonprefix (lfor string strings (.encode string "utf-8")))))

(defn contract-visible [prompt contract]
  (or (in contract prompt)
      (in (cut (json.dumps contract :ensure_ascii False) 1 -1) prompt)
      (in (cut (json.dumps contract) 1 -1) prompt)))

(defn pin-end [case prompt field expected]
  (for [hit (re.finditer (+ (re.escape (json.dumps field)) "\\s*:\\s*") prompt)]
    (try
      (setv [value end] (.raw_decode (json.JSONDecoder) prompt (.end hit)))
      (except [json.JSONDecodeError] (continue)))
    (when (= value expected)
      (return (len (.encode (cut prompt 0 end) "utf-8")))))
  (case.fail (+ "The provider did not receive the complete pinned " field)))

(defn run-repair [case]
  (for [name ["experiment" "ask" "check_project"]]
    (case.assertTrue (callable (getattr project_agent name None)) name))
  (setv witness-code (inner-test "value" 22)
        replies {"plan" `(milestone "Return 22 from value" [~feature] "Keep stable unchanged")
                 "test" `(acceptance ~witness ~witness-code)
                 "edit" `(edits (replace ~feature ~old ~new))}
        stages ["plan" "test" "edit"] prompts [] contracts {} stage None
        real-ask project_agent.ask budget project_agent.default-context-tokens)
  (defn observe-ask [run name contract context #** options]
    (nonlocal stage)
    (setv stage name (get contracts name) contract)
    (real-ask run name contract context #** options))
  (defn provider [#* args #** options]
    (setv found (lfor value (+ (list args) (list (.values options)))
      :if (and (isinstance value str) (in project_agent.syntax value)) value))
    (case.assertEqual (len found) 1 stage)
    (case.assertIn stage replies)
    (.append prompts [stage (get found 0)])
    {"source" (.removeprefix (hy.repr (get replies stage)) "'")
     "subscription" True "input_tokens" 1 "output_tokens" 1})
  (with [directory (TemporaryDirectory)]
    (setv root (/ (Path directory) "repo") out (/ (Path directory) "run"))
    (.mkdir root)
    (for [[name text] (.items {"TODO.md" document feature original regression (inner-test "stable" 7)})]
      (.write-text (/ root name) text :encoding "utf-8"))
    (git-output root "init" "-q")
    (git-output root "config" "user.name" "Prefix Fixture")
    (git-output root "config" "user.email" "fixture@example.invalid")
    (git-output root "add" "--" "TODO.md" feature regression)
    (git-output root "commit" "-qm" "Pin the fixture")
    (setv base (.strip (git-output root "rev-parse" "HEAD")))
    (with [_ (patch "project_agent.check_project" :side-effect check-fixture)
           _ (patch "project_agent.ask" :side-effect observe-ask)]
      (project_agent.experiment root base ["TODO.md"] "Repair value without changing stable."
        provider out :branch branch :confirm-tokens budget :context-tokens budget))
    (setv report (json.loads (.read-text (/ out "report.json") :encoding "utf-8")))
    (case.assertEqual (lfor [name _] prompts name) stages (str report))
    (case.assertEqual (lfor request (get report "requests") (get request "stage")) stages)
    (case.assertIs (get report "baseline" "passed") True)
    (case.assertIs (get report "red" "failed") True)
    (setv attempt (get report "attempts" 0))
    (case.assertIs (get attempt "acceptance" "passed") True)
    (case.assertEqual (get attempt "acceptance" "tests") (get report "red" "tests"))
    (case.assertIs (get attempt "regressions" "passed") True)
    (case.assertEqual (get attempt "regressions" "tests") (get report "baseline" "tests"))
    (case.assertEqual (git-output root "show" (+ branch ":" feature)) (.replace original old new))
    (case.assertEqual (git-output root "show" (+ branch ":" witness)) witness-code)
    (for [request (get report "requests")]
      (setv info (get request "context"))
      (case.assertLessEqual (+ (get info "estimated_input_tokens") (get info "output_reserve")) budget)))
  (setv required 0)
  (for [[name prompt] (cut prompts 1 None)]
    (case.assertTrue (contract-visible prompt (get contracts name)) name)
    (setv required (max required
      (pin-end case prompt "documents" {"TODO.md" document})
      (pin-end case prompt "sources" {feature original}))))
  [(dict prompts) contracts required (len prompts)])

(defclass FixturePreflight [unittest.TestCase]
  (defn test-recorded-repair-reaches-publication [self]
    (run-repair self)))

(defclass CrossStagePrefix [unittest.TestCase]
  (defn test-witness-and-edit-share-complete-pins [self]
    (setv [prompts contracts required calls] (run-repair self)
          stages ["test" "edit"]
          ;; The old framing diverged within these headers, before either JSON body.
          headers (lfor stage stages (+ project_agent.syntax "\n" (get contracts stage) "\n"))
          legacy (common-bytes headers)
          observed (common-bytes (lfor stage stages (get prompts stage)))
          metric f"Legacy shared UTF-8 bytes: {legacy}; recorded: {observed}; complete pins end at byte {required}; provider calls: {calls}.")
    (self.assertLess legacy (min (lfor header headers (len (.encode header "utf-8")))))
    (self.assertGreaterEqual observed required metric)
    (self.assertGreater observed legacy metric)
    (print metric)))
