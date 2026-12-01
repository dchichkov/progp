(import json subprocess unittest)
(import pathlib [Path])
(import tempfile [TemporaryDirectory])
(import unittest.mock [patch])
(import project_agent)
(import project_fixture [check-fixture])
(import test_acceptance_source_anchor [acceptance field regression])

(defn run-document-reads [case requests]
  (with [folder (TemporaryDirectory)]
    (setv root (Path folder) repo (/ root "repo") out (/ root "run")
          feedback (/ repo "FEEDBACK.md") prompts []
          lines (+ ["# Feedback" "" "## GUIDELINES.arti review"]
                   (lfor n (range 1 39) (+ "Pinned review line " (str n)))
                   ["## GUIDELINES.arti follow-up"])
          pinned (+ (.join "\n" lines) "\n"))
    (.mkdir repo)
    (defn git [#* args]
      (.strip (subprocess.check-output ["git" "-C" (str repo) #* args]
                                        :text True :stderr subprocess.STDOUT)))
    (git "init" "--quiet")
    (.write-text (/ repo "README.md") "Generated answer project.\n")
    (.write-text (/ repo "TODO.md") "- Read [the review](FEEDBACK.md).\n")
    (.write-text (/ repo "GUIDELINES.md") "Keep the existing regression intact.\n")
    (.write-text feedback pinned)
    (.write-text (/ repo "answer.hy") "(defn answer [] 0)\n(defn unchanged [] 7)\n")
    (.write-text (/ repo "test_probe_regression.hy") regression)
    (git "add" "--" ".")
    (git "-c" "user.name=Fixture" "-c" "user.email=fixture@example.test"
         "-c" "commit.gpgsign=false" "commit" "--quiet" "-m" "Pin the review and answer fixture")
    (setv ref (git "rev-parse" "HEAD")
          stage-replies (iter [
            "(milestone \"Return one without changing the existing regression.\" [\"answer.hy\"] \"Check a second generated answer.\")"
            (+ "(acceptance \"test_probe_acceptance.hy\" " (json.dumps acceptance) ")")
            "(edits (replace \"answer.hy\" \"(defn answer [] 0)\" \"(defn answer [] 1)\"))"
            "(review \"Changing only the answer leaves the independent regression intact.\" 8)"]))
    (defn provider [_policy prompt]
      (when (.startswith (get (.splitlines prompt) 1) "Return (acceptance")
        (setv index (len prompts))
        (.append prompts prompt)
        (when (= index 0)
          (.write-text feedback "## GUIDELINES.arti in the working tree only\nUncommitted replacement.\n"))
        (when (< index (len requests))
          (return {"fixture" True "source" (get requests index)}))
        (.write-text feedback pinned))
      {"fixture" True "source" (next stage-replies)})
    (with [(patch "project_agent.check_project" :side-effect check-fixture)]
      (project_agent.experiment repo ref ["README.md" "FEEDBACK.md"] "Repair the generated answer using the pinned FEEDBACK.md review." provider out))
    (setv report (/ out "report.json"))
    (case.assertTrue (.is-file (/ out "change.patch"))
      (if (.is-file report) (.read-text report) "The fixture did not verify a patch."))
    (case.assertEqual (len prompts) (+ 1 (len requests)))
    [prompts lines]))

(setv numeric-read "(context-read \"documents\" \"FEEDBACK.md\" 3 35)"
      literal-read "(context-read \"documents\" \"FEEDBACK.md\" \"GUIDELINES.arti\" 35)")

(defn assert-pinned-excerpt [case prompt lines]
  (setv excerpt (field prompt "requested_excerpt"))
  (case.assertIsNotNone excerpt
    (str (or (field prompt "context_read_error") "No pinned document excerpt was delivered.")))
  (case.assertEqual [(get excerpt "field") (get excerpt "member")
                     (get excerpt "start") (get excerpt "total_lines") (get excerpt "text")]
                    ["documents" "FEEDBACK.md" 3 (len lines) (.join "\n" (cut lines 2 37))]))

(defclass FixturePreflight [unittest.TestCase]
  (defn test_numeric_document_read_and_verified_repair [self]
    (setv [prompts lines] (run-document-reads self [numeric-read]))
    (assert-pinned-excerpt self (get prompts 1) lines)))

(defclass DocumentLiteralAnchor [unittest.TestCase]
  (defn test_literal_and_numeric_reads_return_the_same_pinned_excerpt [self]
    (setv [prompts lines] (run-document-reads self [literal-read numeric-read]))
    (assert-pinned-excerpt self (get prompts 2) lines)
    (assert-pinned-excerpt self (get prompts 1) lines)))
