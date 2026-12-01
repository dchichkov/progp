(import hy unittest)
(import pathlib [Path])
(import tempfile [TemporaryDirectory])
(import unittest.mock [patch])
(import hy.models [Expression])
(import project_fixture [replay])
(import project_forms [acceptance])
(import test_developer_call_case :as cases)

(setv example "(call-case \"shift_value\" \"shift\" [7 4] 11)"
      signature "(call-case \"module\" \"function\" [args ...] expected)")

(defn recorded-repair [case mode]
  ;; Reuse the existing fixture and its pinned preflight, red, green, and regression checks.
  (setv plans [] witnesses [] submitted [] failure None
        proposal `(acceptance "test_value.hy" ~(hy.read example)))
  (defn record [plan test edit review]
    (setv fallback (replay plan test edit review))
    (defn reply [policy prompt]
      (setv contract (get (.splitlines prompt) 1)
            text (.replace prompt (+ (chr 92) (chr 34)) (chr 34)))
      (when (.startswith contract "Return (milestone")
        (.append plans text)
        (when (and (= mode "plan") (= (len plans) 1))
          (return {"fixture" True "source" "(help call-case)"})))
      (when (.startswith contract "Return (acceptance")
        (.append witnesses text)
        (when (and (= mode "control") (= (len witnesses) 1))
          (return {"fixture" True "source" "(context-read \"documents\" \"GUIDELINES.md\" 1 1)"}))
        (when (and (= mode "witness") (= (len witnesses) 1))
          (return {"fixture" True "source" "(help call-case)"}))
        (when (and (= mode "witness") (= (len witnesses) 2))
          (setv start (.find text example))
          (when (>= start 0)
            (setv shown (cut text start (+ start (len example))))
            (.append submitted shown)
            (return {"fixture" True "source" (+ "(acceptance \"test_value.hy\" " shown ")")}))))
      (fallback policy prompt))
    reply)
  (with [_ (patch "test_developer_call_case.replay" :new record)]
    (try
      (cases.exercise case cases.shift proposal 7 11)
      (except [error [AssertionError ValueError]]
        (setv failure (str error)))))
  [failure plans witnesses submitted])

(defclass FixturePreflight [unittest.TestCase]
  (defn test_existing_context_round_trip_and_call_case_repair [self]
    (setv [failure plans prompts submitted] (recorded-repair self "control"))
    (.assertIsNone self failure failure)
    (.assertGreaterEqual self (len prompts) 2)))

(defclass ProjectCallCaseHelp [unittest.TestCase]
  (defn test_witness_help_example_runs_through_verified_repair [self]
    (setv [failure plans prompts submitted] (recorded-repair self "witness"))
    (.assertEqual self submitted [example]
      (+ "The witness turn must answer scoped help with a runnable example: " (str failure)))
    (setv [before after] (cut prompts 0 2))
    (.assertGreater self (.count after signature) (.count before signature)
      "The help response must add the call-case signature.")
    (.assertGreater self (.count after example) (.count before example)
      "The submitted example must come from the help response.")
    (.assertIsNone self failure failure)
    (setv shown (hy.read (get submitted 0))
          incomplete (Expression (cut shown 0 -1)))
    (with [tmp (TemporaryDirectory)]
      (setv root (Path tmp) name "test_bad_call_case.hy")
      (acceptance `(acceptance ~name ~shown) root)
      (with [_ (.assertRaises self ValueError)]
        (acceptance `(acceptance ~name ~incomplete) root))))

  (defn test_plan_turn_does_not_offer_or_serve_call_case_help [self]
    (setv [failure plans prompts submitted] (recorded-repair self "plan"))
    (.assertTrue self plans "The provider must try scoped help on a real plan turn.")
    (.assertNotIn self "(help call-case)" (get plans 0))
    (for [prompt plans]
      (.assertNotIn self signature prompt)
      (.assertNotIn self example prompt))))
