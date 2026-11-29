(import inspect json re subprocess unittest)
(import pathlib [Path])
(import tempfile [TemporaryDirectory])
(import unittest.mock [patch])
(import agent_forms [source-of])
(import project_agent)
(import project_fixture [check-fixture replay])

(setv regression "(import unittest)
(import answer [unchanged])
(defclass Regression [unittest.TestCase]
  (defn test_unchanged [self] (.assertEqual self (unchanged) 7)))
"
      acceptance "(import unittest)
(import answer [answer unchanged])
(defclass FixturePreflight [unittest.TestCase]
  (defn test_existing_call [self] (.assertEqual self (unchanged) 7)))
(defclass Answer [unittest.TestCase]
  (defn test_answer [self] (.assertEqual self (answer) 1)))
")

(defn source-paths []
  [(Path (inspect.getfile project_agent.Journal)) (Path (inspect.getfile check-fixture))])

(defn field [prompt key]
  (setv m (re.search (+ (json.dumps key) r"\s*:\s*") prompt))
  (when m (get (.raw-decode (json.JSONDecoder) prompt (.end m)) 0)))

(defn read-source [member start count]
  `(context-read "sources" ~member ~start ~count))

(defn run-probe [self member start count [followups None]]
  (with [folder (TemporaryDirectory)]
    (setv root (Path folder) repo (/ root "repo") out (/ root "run") prompts [])
    (.mkdir repo)
    (defn git [#* args]
      (.strip (subprocess.check-output ["git" "-C" (str repo) #* args] :text True :stderr subprocess.STDOUT)))
    (git "init" "--quiet")
    (.write-text (/ repo "README.md") "Generated answer fixture.\n")
    (.write-text (/ repo "GUIDELINES.md") "Judge whether the answer changes without disturbing the existing check.\n")
    (.write-text (/ repo "answer.hy") "(defn answer [] 0)\n(defn unchanged [] 7)\n")
    (.write-text (/ repo "test_probe_regression.hy") regression)
    (.write-text (/ repo "not_selected.hy") "(defn unselected [] \"generated unselected body\")\n")
    (setv selected ["answer.hy"])
    (for [source (source-paths)]
      (.write-bytes (/ repo source.name) (.read-bytes source))
      (.append selected source.name))
    (git "add" "--" ".")
    (git "-c" "user.name=Fixture" "-c" "user.email=fixture@example.test" "-c" "commit.gpgsign=false" "commit" "--quiet" "-m" "Pin generated fixture")
    (setv ref (git "rev-parse" "HEAD")
          fallback (replay
            `(milestone "Return one from the generated answer without changing the regression." ~selected "Check a second generated answer.")
            `(acceptance "test_probe_acceptance.hy" ~acceptance)
            '(edits (replace "answer.hy" "(defn answer [] 0)" "(defn answer [] 1)"))
            '(review "Changing only the answer leaves the independent regression intact." 8)))
    (defn provider [policy prompt]
      (when (.startswith (get (.splitlines prompt) 1) "Return (acceptance")
        (.append prompts prompt)
        (setv i (- (len prompts) 2)
              request (cond (= i -1) (read-source member start count)
                            (and followups (< i (len followups))
                                 (field (get prompts 1) "requested_excerpt")) (get followups i)))
        (when request (return {"fixture" True "source" (source-of request)})))
      (fallback policy prompt))
    (with [checked (patch "project_agent.check_project" :side-effect check-fixture)]
      (project_agent.experiment repo ref None (+ "Repair the generated answer using pinned setup in " member) provider out))
    (setv report (/ out "report.json"))
    (.assertTrue self (.is-file (/ out "change.patch")) (if (.is-file report) (.read-text report) "The inner experiment did not verify a patch."))
    (.assertTrue self (.is-file (/ out "activity.sqlite3")))
    (setv suites (lfor call checked.call_args_list
                   (if (> (len call.args) 1) (get call.args 1) (get call.kwargs "modules"))))
    (for [name ["test_probe_acceptance" "test_probe_regression"]]
      (.assertTrue self (any (gfor suite suites (in name suite))) (str suites)))
    (.assertGreaterEqual self (len prompts) 2)
    prompts))

(defn assert-excerpt [self prompts source start count]
  (setv prompt (get prompts 1) excerpt (field prompt "requested_excerpt"))
  (.assertIsNotNone self excerpt (or (field prompt "context_read_error") "The acceptance provider received no source excerpt."))
  (.assertEqual self (.get excerpt "member") source.name)
  (.assertEqual self (.get excerpt "start") start)
  (setv lines (.splitlines (.read-text source)))
  (.assertEqual self (.get excerpt "text") (.join "\n" (cut lines (- start 1) (+ (- start 1) count))))
  excerpt)

(defn first-line [source anchor]
  (next (gfor [number line] (enumerate (.splitlines (.read-text source)) 1) :if (in anchor line) number)))

(defclass FixturePreflight [unittest.TestCase]
  (defn test_numeric_source_read_and_verified_repair [self]
    (setv source (get (source-paths) 0) prompts (run-probe self source.name 1 5))
    (assert-excerpt self prompts source 1 5)))

(defclass AcceptanceSourceAnchors [unittest.TestCase]
  (defn test_journal_constructor_and_unselected_source [self]
    (setv source (get (source-paths) 0)
          declaration (re.search r"(?m)^[ \t]*((?:\(defclass|class) Journal)\b" (.read-text source)))
    (.assertIsNotNone self declaration "Locate the real Journal class in the pinned source.")
    (setv anchor (.group declaration 1)
          prompts (run-probe self source.name anchor 80 [(read-source "not_selected.hy" "defn unselected" 5)])
          excerpt (assert-excerpt self prompts source (first-line source anchor) 80)
          params (. (inspect.signature project_agent.Journal) parameters))
    (for [name ["path" "backend"]]
      (.assertIn self name params)
      (.assertIs self (. (get params name) default) inspect.Parameter.empty)
      (.assertRegex self (get excerpt "text") (+ "\\b" name "\\b")))
    (.assertGreaterEqual self (len prompts) 3)
    (setv denied (get prompts 2))
    (.assertTrue self (field denied "context_read_error") "A tracked but unselected source must not be readable by anchor.")
    (.assertNotIn self "generated unselected body" denied))

  (defn test_check_fixture_literal_signature_no_match_and_limits [self]
    (setv source (get (source-paths) 1) member source.name
          signature "(defn check-fixture [checkout modules]"
          more `(inspect ~(read-source member 1 1) ~(read-source member 2 1) ~(read-source member 81 1))
          prompts (run-probe self member signature 200 [(read-source member "generated absent anchor [7391]" 4) more])
          excerpt (assert-excerpt self prompts source (first-line source signature) 80))
    (.assertTrue self (.startswith (get excerpt "text") signature))
    (.assertEqual self (.get excerpt "remaining_reads") 3)
    (.assertGreaterEqual self (len prompts) 4)
    (.assertRegex self (or (field (get prompts 2) "context_read_error") "") r"(?i)(no.{0,60}(match|anchor|contain)|not (found|match|occur)|could not find)")
    (setv last-excerpt (field (get prompts 3) "requested_excerpt"))
    (.assertIsNotNone self last-excerpt)
    (.assertEqual self (.get last-excerpt "start") 81)
    (.assertEqual self (.get last-excerpt "remaining_reads") 0)))
