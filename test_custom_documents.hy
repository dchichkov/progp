(import os re unittest)
(import pathlib [Path])
(import tempfile [TemporaryDirectory])
(import unittest.mock [patch])
(import git_publish [git])
(import project_agent [experiment])

(defclass CustomDocuments [unittest.TestCase]
  (defn test_custom_documents_and_pinned_review_rubric [self]
    (with [folder (TemporaryDirectory)]
      (setv home (.resolve (Path folder)) root (/ home "project")
            pinned "Judge cobalt-orchid; give one sentence and a score."
            dirty "Judge copper-moth; give one sentence and a score."
            updated "(setv answer 2)\n")
      (.mkdir root)
      (git root "init" "-b" "main")
      (git root "config" "user.name" "Test")
      (git root "config" "user.email" "test@example.invalid")
      (for [[name content] (.items {"ALPHA.md" "amber-lantern note"
                                     "ZETA.md" "silver-reef note"
                                     "GUIDELINES.md" pinned
                                     "fixture_value.hy" "(setv answer 1)\n"
                                     "test_base.hy" "(import unittest)\n(import fixture_value [answer])\n(defclass Base [unittest.TestCase] (defn test_answer_is_an_integer [self] (.assertIsInstance self answer int)))\n"})]
        (.write-text (/ root name) content))
      (git root "add" ".")
      (git root "commit" "-m" "Track fixture documents")
      (.write-text (/ root "GUIDELINES.md") dirty)

      (setv responses ["(inspect [\"fixture_value.hy\"])"
                        "(milestone \"Return two\" [\"fixture_value.hy\"] \"Add a reusable Lisp tie-break at successor selection that prefers fewer changed files among equally scored verified candidates and preserves stable order when changed-file counts also tie.\")"
                        "(acceptance \"test_answer.hy\" \"(import unittest) (import fixture_value [answer]) (defclass Answer [unittest.TestCase] (defn test_answer_is_two [self] (.assertEqual self answer 2)))\")"
                        "(edits (replace \"fixture_value.hy\" \"(setv answer 1)\" \"(setv answer 2)\"))"
                        "(review \"The constant directly expresses the goal.\" 8)"])
      (defn check [checkout modules]
        (setv passes (or (= modules ["test_base"])
                         (= (.read-text (/ checkout "fixture_value.hy")) updated)))
        {"tests" (len modules) "passed" passes "failed" (not passes)
         "log" (if passes "OK" "answer differs")})
      (defn select [name docs [finish False]]
        (setv calls [])
        (defn propose [policy prompt]
          (.append calls (str prompt))
          (if finish
              {"fixture" True "source" (get responses (- (len calls) 1))}
              {"error" "Document selection captured"}))
        [(experiment root (git root "rev-parse" "HEAD") docs "Return two" propose (/ home name)) calls])
      (defn selected [prompt]
        (re.findall "silver-reef|amber-lantern|cobalt-orchid|copper-moth" prompt))

      (with [state (patch.dict os.environ {"XDG_STATE_HOME" (str (/ home "state"))})
             ci (patch "project_agent.check_project" :side_effect check)]
        (setv [report calls] (select "omitted" ["ZETA.md" "ALPHA.md"] True)
              discovery (next (iter calls) ""))
        (.assertIn self pinned discovery "Custom document selection omitted the tracked root GUIDELINES.md")
        (.assertEqual self ["silver-reef" "amber-lantern" "cobalt-orchid"] (selected discovery))
        (.assertEqual self "passed" (get report "status") report)
        (.assertEqual self (len responses) (len calls) report)
        (setv review-prompt (get calls -1))
        (.assertIn self pinned review-prompt)
        (.assertNotIn self dirty review-prompt)

        (setv [_ calls] (select "explicit" ["ZETA.md" "GUIDELINES.md" "ALPHA.md" "GUIDELINES.md"]))
        (.assertEqual self ["silver-reef" "cobalt-orchid" "amber-lantern"]
                      (selected (next (iter calls) "")))

        (git root "rm" "-f" "GUIDELINES.md")
        (git root "commit" "-m" "Remove tracked rubric")
        (.write-text (/ root "GUIDELINES.md") dirty)
        (setv [_ calls] (select "missing" ["ZETA.md" "ALPHA.md"]))
        (.assertEqual self ["silver-reef" "amber-lantern"]
                      (selected (next (iter calls) "")))))))