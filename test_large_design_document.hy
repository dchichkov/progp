(import json os re unittest)
(import pathlib [Path])
(import tempfile [TemporaryDirectory])
(import unittest.mock [patch])
(import git_publish [git])
(import project_agent [experiment])
(import project_fixture [check-fixture])
(import repo_files [read-file snapshot])

(setv design-name "DESIGN-NOTES.md")

(defn document-member [prompt]
  (for [line (reversed (.splitlines prompt))]
    (when (not (.startswith (.lstrip line) "{")) (continue))
    (try
      (setv body (json.loads line))
      (except [json.JSONDecodeError] (continue)))
    (when (isinstance body dict)
      (for [[field members] (.items body)]
        (when (and (isinstance members dict) (in design-name members))
          (return [field (get members design-name)])))))
  None)

(defn run-design-fixture [self large]
  (with [folder (TemporaryDirectory)]
    (setv home (.resolve (Path folder)) root (/ home "project")
          requirement "pinned-design-requirement: Set the fixture answer to 2."
          dirty "dirty-design-requirement: Set the fixture answer to 9."
          tail "design-tail-outside-the-excerpt-cap"
          background (* "Synthetic design background. " 12))
    (defn design-line [text]
      (if large (cut (+ text " " background) 0 255) text))
    (setv lines (* [(design-line ".")] 768)
          (get lines 759) (design-line requirement)
          (get lines 767) (design-line tail)
          document (+ (.join "\n" lines) "\n"))
    (when large (.assertEqual self (* 192 1024) (len (.encode document "ascii"))))
    (.mkdir root)
    (git root "init" "-b" "main")
    (git root "config" "user.name" "Test")
    (git root "config" "user.email" "test@example.invalid")
    (.write-bytes (/ root design-name) (.encode document "ascii"))
    (.write-text (/ root "GUIDELINES.md") "Judge the verified change in one sentence and give a score.\n")
    (.write-text (/ root "design_fixture_value.hy") "(setv answer 1)\n")
    (.write-text (/ root "test_design_fixture_base.hy")
      (+ "(import unittest)\n(import design_fixture_value [answer])\n"
         "(defclass DesignBase [unittest.TestCase]\n"
         "  (defn test_answer_is_an_integer [self] (.assertIsInstance self answer int)))\n"))
    (git root "add" ".")
    (git root "commit" "-m" "Pin the design and fixture")
    (setv base (git root "rev-parse" "HEAD") calls [] pending [])
    (.write-text (/ root design-name) (.replace document requirement dirty))

    (defn propose [policy prompt]
      (setv prompt (str prompt))
      (.append calls prompt)
      (cond
        (= (len calls) 1)
        (do
          (setv member (document-member prompt)
                field (if (is member None) "documents" (get member 0)))
          {"fixture" True "source" (+ "(context-read " (json.dumps field) " "
                                       (json.dumps design-name) " 736 80)")})
        (= (len calls) 2)
        (do
          (setv found (re.search r"pinned-design-requirement: Set the fixture answer to ([0-9]+)\." prompt))
          (if (or (is found None) (in dirty prompt))
              {"error" "The design read did not return the pinned requirement."}
              (do
                (setv target (.group found 1)
                      test-source (+ "(import unittest)\n(import design_fixture_value [answer])\n"
                                     "(defclass DesignTarget [unittest.TestCase]\n"
                                     "  (defn test_requested_answer [self] (.assertEqual self answer " target ")))\n"))
                (.extend pending
                  [(+ "(acceptance \"test_design_fixture_target.hy\" " (json.dumps test-source) ")")
                   (+ "(edits (replace \"design_fixture_value.hy\" \"(setv answer 1)\" "
                      (json.dumps (+ "(setv answer " target ")")) "))")
                   "(review \"The constant matches the pinned requirement.\" 8)"])
                {"fixture" True "source" (+ "(milestone " (json.dumps (.group found 0))
                                             " [\"design_fixture_value.hy\"] \"Verify the next design change.\")")})))
        pending {"fixture" True "source" (.pop pending 0)}
        True {"error" "Unexpected fixture provider turn."}))

    (with [state (patch.dict os.environ {"XDG_STATE_HOME" (str (/ home "state"))})
           checker (patch "project_agent.check_project" :side-effect check-fixture)]
      (setv report (experiment root base [design-name]
                     "Implement the requirement near the end of the selected design document."
                     propose (/ home "run"))))
    (.assertGreaterEqual self (len calls) 1 report)
    (when large
      (setv initial (get calls 0) member (document-member initial))
      (.assertIsNotNone self member "Planning must show a reference to the selected document.")
      (.assertTrue self (get member 1) "The document reference must not be empty.")
      (.assertLess self (len (json.dumps (get member 1))) 8192 "The document reference must be compact.")
      (.assertFalse self (in requirement initial) "The late requirement leaked into the initial prompt.")
      (with [limit (.assertRaisesRegex self ValueError "128 KiB")]
        (read-file {:snapshot (snapshot root base)} design-name)))
    (.assertGreaterEqual self (len calls) 2 report)
    (.assertTrue self (in requirement (get calls 1)) "The context read must reveal the pinned requirement.")
    (.assertFalse self (in dirty (get calls 1)) "The context read must not use the dirty worktree.")
    (when large
      (.assertFalse self (in tail (get calls 1)) "The 80-line request must still respect the excerpt character cap."))
    (.assertEqual self requirement (.get (.get report "milestone" {}) "claim") report)
    (.assertEqual self "passed" (.get report "status") report)))

(defclass FixturePreflight [unittest.TestCase]
  (defn test_plan_and_verify_with_small_pinned_document [self]
    (run-design-fixture self False)))

(defclass LargeDesignDocument [unittest.TestCase]
  (defn test_plan_and_verify_from_large_pinned_document_excerpt [self]
    (run-design-fixture self True)))
