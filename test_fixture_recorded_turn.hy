(import json sys unittest hy)
(import project_agent project_fixture)
(import agent_forms [source-of])

(setv pin '(context-read "sources" "turn-fixture.hy" 2 1)
      terminal "(acceptance \"test_turn.hy\"  \"(import unittest)\")"
      contract "Return (acceptance \"test_turn.hy\" \"Hy unittest source\")."
      context {"sources" {"turn-fixture.hy" "(defn alpha []\n  :violet)"}})

(defn check-turn [case invoke]
  ;; Observe the real ask without replacing it or depending on how it is imported.
  (setv ask-code project_agent.ask.__code__ calls 0 sources []
        previous (sys.getprofile))
  (defn observe [frame event value]
    (nonlocal calls)
    (when (and (= event "call") (is frame.f_code ask-code))
      (+= calls 1))
    (when (and (= event "return") (isinstance value dict) (in "source" value))
      (.append sources (get value "source"))))
  (sys.setprofile observe)
  (try
    (setv [answer prompts] (invoke))
    (finally (sys.setprofile previous)))
  (case.assertEqual calls 1)
  (case.assertIn terminal sources)
  (case.assertEqual answer '(acceptance "test_turn.hy" "(import unittest)"))
  (case.assertEqual (len prompts) 2)
  (setv [first second] (lfor prompt prompts (.split prompt "\n" 2)))
  (case.assertTrue (.startswith (get first 1) contract))
  (case.assertNotIn "requested_excerpt" (json.loads (get first 2)))
  (setv body (json.loads (get second 2)))
  (case.assertIn "requested_excerpt" body)
  (setv excerpt (get body "requested_excerpt"))
  (case.assertEqual
    (lfor key ["field" "member" "start" "total_lines" "text"] (.get excerpt key))
    ["sources" "turn-fixture.hy" 2 2 "  :violet)"]))

(defclass FixturePreflight [unittest.TestCase]
  (defn test_real_ask_fixture_contract [self]
    (defn baseline []
      (setv prompts [] replies (iter [(source-of pin) terminal]))
      (defn backend [_ prompt]
        (.append prompts prompt)
        {"source" (next replies) "fixture" True})
      [(project_agent.ask {:invoke backend :report {"requests" []} :confirm-tokens 100000}
                          "test" contract context)
       prompts])
    (check-turn self baseline)))

(defclass RecordedTurn [unittest.TestCase]
  (defn test_lisp_read_and_verbatim_terminal_script [self]
    (setv turn (getattr project_fixture "recorded_turn" None))
    (.assertTrue self (callable turn) "project_fixture must expose recorded-turn")
    (check-turn self (fn [] (turn "test" [pin terminal] contract context))))

  (defn test_defaults_and_script_exhaustion [self]
    (setv turn (getattr project_fixture "recorded_turn" None))
    (.assertTrue self (callable turn) "project_fixture must expose recorded-turn")
    (setv [answer prompts] (turn "test" ['(done)]))
    (.assertEqual self answer '(done))
    (.assertEqual self (len prompts) 1)
    (.assertRaisesRegex self Exception "(?i)(exhaust|ran out|no .*repl|script.*end)"
                       turn "test" [pin] contract context))

  (defn test_four_stage_replay_contract [self]
    (setv plan '(milestone "Read a pin." ["turn-fixture.hy"] "Read another.")
          test '(acceptance "test_turn.hy" "(import unittest)")
          edit '(edits (replace "turn-fixture.hy" ":violet" ":amber"))
          review '(review "The pin identifies the selected line." 8)
          backend (project_fixture.replay plan test edit review))
    (for [[prefix form] [["Return (milestone" plan] ["Return (acceptance" test]
                         ["Return (edits" edit] ["Apply GUIDELINES.md" review]]]
      (setv reply (backend None (+ "protocol\n" prefix "\n{}")))
      (.assertIs self (get reply "fixture") True)
      (.assertEqual self (hy.read (get reply "source")) form))))
