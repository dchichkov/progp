(import json os re unittest)
(import pathlib [Path])
(import tempfile [TemporaryDirectory])
(import unittest.mock [patch])
(import git_publish [git])
(import project_agent [experiment])
(import project_fixture [check-fixture])
(import repo_files [read-file snapshot])

(defn run-selected-design [self overlap]
  (with [folder (TemporaryDirectory)]
    (setv home (.resolve (Path folder)) root (/ home "project")
          design "DESIGN-NOTES.md" product "design_fixture_value.hy"
          old "(setv answer 1)" marker "generated-design-padding-marker"
          requirement "pinned-design-requirement: Set the fixture answer to 2."
          dirty "dirty-design-requirement: Set the fixture answer to 9."
          tail "design-tail-not-requested" calls [] pending [])
    (setv lines (* [(.ljust marker 255 "x")] 768)
          (get lines 759) (.ljust requirement 255)
          (get lines 767) (.ljust tail 255)
          document (+ (.join "\n" lines) "\n")
          paths (if overlap [design product] [product]))
    (.assertEqual self (* 192 1024) (len (.encode document "ascii")))
    (.mkdir root)
    (git root "init" "-b" "main")
    (git root "config" "user.name" "Test")
    (git root "config" "user.email" "test@example.invalid")
    (.write-bytes (/ root design) (.encode document "ascii"))
    (.write-text (/ root "GUIDELINES.md") "Judge the verified change in one sentence and give a score.\n")
    (.write-text (/ root product) (+ old "\n"))
    (.write-text (/ root "test_design_fixture_base.hy")
      (+ "(import unittest)\n(import design_fixture_value [answer])\n"
         "(defclass DesignBase [unittest.TestCase]\n"
         "  (defn test_answer_is_an_integer [self] (.assertIsInstance self answer int)))\n"))
    (git root "add" ".")
    (git root "commit" "-m" "Pin the generated design and product")
    (setv base (git root "rev-parse" "HEAD"))
    (.write-text (/ root design) (.replace document requirement dirty))
    (with [limit (.assertRaisesRegex self ValueError "128 KiB")]
      (read-file {:snapshot (snapshot root base)} design))

    (defn propose [policy prompt]
      (setv prompt (str prompt))
      (.append calls prompt)
      (cond
        (= (len calls) 1)
        {"fixture" True "source" (+ "(inspect [" (.join " " (map json.dumps paths)) "])")}
        (= (len calls) 2)
        {"fixture" True "source" (+ "(context-read \"documents\" " (json.dumps design) " 756 8)")}
        (= (len calls) 3)
        (do
          (setv found (re.search r"pinned-design-requirement: Set the fixture answer to ([0-9]+)[.]" prompt))
          (if (or (is found None) (in dirty prompt))
              {"error" "The documents read did not return the pinned requirement."}
              (do
                (setv target (.group found 1)
                      witness (+ "(import unittest)\n(import design_fixture_value [answer])\n"
                                 "(defclass DesignTarget [unittest.TestCase]\n"
                                 "  (defn test_requested_answer [self] (.assertEqual self answer " target ")))\n"))
                (.extend pending
                  [(+ "(acceptance \"test_design_fixture_target.hy\" " (json.dumps witness) ")")
                   (+ "(edits (replace " (json.dumps product) " " (json.dumps old) " "
                      (json.dumps (+ "(setv answer " target ")")) "))")
                   "(review \"The product value matches the pinned requirement.\" 8)"])
                {"fixture" True "source" (+ "(milestone " (json.dumps (.group found 0))
                                             " [" (.join " " (map json.dumps paths)) "]"
                                             " \"Verify the next generated design requirement.\")")})))
        pending {"fixture" True "source" (.pop pending 0)}
        True {"error" "Unexpected provider turn; the milestone is not resubmitted."}))

    (with [state (patch.dict os.environ {"XDG_STATE_HOME" (str (/ home "state"))})
           checker (patch "project_agent.check_project" :side-effect check-fixture)]
      (try
        (setv report (experiment root base [design]
                       "Read the selected design near its end and repair only the product value."
                       propose (/ home "run")))
        (except [error Exception]
          (if (and overlap (in (+ "File exceeds the 128 KiB text limit: " design) (str error)))
              (setv report {"status" "context-rejected" "error" (str error)})
              (raise)))))
    (.assertEqual self "passed" (.get report "status") report)
    (.assertEqual self 6 (len calls) report)
    (.assertIn self old (get calls 1) "Planning inspection must still show the small source.")
    (.assertNotIn self requirement (get calls 0))
    (.assertNotIn self requirement (get calls 1) "Inspecting the selection must not inline the late requirement.")
    (.assertIn self requirement (get calls 2) "The documents read must return the requirement from the pin.")
    (.assertEqual self requirement (.get (.get report "milestone" {}) "claim") report)
    (for [prompt calls]
      (.assertNotIn self dirty prompt "The dirty worktree must not supply the design.")
      (.assertNotIn self tail prompt "No prompt should inline the unread design tail.")
      (.assertLessEqual self (.count prompt marker) 16 "The opted-in document must stay compact in every prompt."))))

(defclass FixturePreflight [unittest.TestCase]
  (defn test_ordinary_developer_with_document_only_in_documents [self]
    (run-selected-design self False)))

(defclass SelectedDesignContext [unittest.TestCase]
  (defn test_ordinary_developer_with_document_also_in_selection [self]
    (run-selected-design self True)))
