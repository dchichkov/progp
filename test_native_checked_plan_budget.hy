(import unittest)
(import pathlib [Path])
(import tempfile [TemporaryDirectory])
(import time [monotonic])
(import unittest.mock [patch])
(import git_publish [git])
(import plan_submission [project-caps])
(import prog_eval [compile-prog read-prog])
(import project_agent [experiment])
(import project_fixture [check-fixture replay])
(import run_budget [InsufficientTokens active allocate run-budget])

(setv objective "Set the fixture flag without changing the invariant.")

(defn exercise [case seconds]
  (setv worker-reply (replay
          '(milestone "Set the fixture flag." ["fixture_flag.hy"] "Keep the invariant unchanged.")
          '(acceptance "test_native_budget_flag.hy" "(import unittest)\n(import fixture_flag [flag])\n(defclass Flag [unittest.TestCase]\n  (defn test-flag [self] (.assertEqual self flag 1)))\n")
          '(edits (replace "fixture_flag.hy" "(setv flag 0)" "(setv flag 1)"))
          '(review "The edit changes only the fixture flag." 8))
        remaining (.get (project-caps) "remaining-tokens")
        menus [] observations [] report {})
  (.assertTrue case (callable remaining) "Checked plans must expose remaining-tokens.")
  (defn provider [policy prompt]
    (.append menus prompt)
    (.assertIn case "with-tokens" prompt)
    (when (is-not seconds None)
      (.assertIn case "(with-budget " prompt "The native menu received by the provider must advertise with-budget.")
      (.assertTrue case (callable (.get (project-caps) "with-budget")) "The advertised operation must be callable in checked plans."))
    (setv body "(fn [] (worker repo target))"
          bounded (if (is seconds None)
                    f"(with-tokens 100000 {body})"
                    f"(with-budget 100000 {seconds} {body})"))
    (+ "(run-plan (defprog dispatch [repo worker target] " bounded
       ") coder (goal \"Set the fixture flag.\" \"test_native_budget_flag\"))"))
  (defn invoke-worker [policy prompt]
    (when (and (not menus) (.startswith (get (.splitlines prompt) 1) "Return (milestone"))
      (return {"fixture" True "source" (provider policy prompt)
               "usage" {"input_tokens" 0 "output_tokens" 0}}))
    (when (.startswith (get (.splitlines prompt) 1) "Return (milestone")
      (setv child (.get active))
      (.append observations [child (.time-left parent) (.time-left child) (remaining)]))
    (setv reply (worker-reply policy prompt)
          (get reply "usage") {"input_tokens" 0 "output_tokens" 0})
    reply)
  (with [scratch (TemporaryDirectory)]
    (setv dir (Path scratch) root (/ dir "repo"))
    (.mkdir root)
    (git root "init" "-q")
    (.write-text (/ root "fixture_flag.hy") "(setv flag 0)\n(setv invariant 7)\n")
    (.write-text (/ root "test_native_budget_baseline.hy") "(import unittest)\n(import fixture_flag [invariant])\n(defclass Baseline [unittest.TestCase]\n  (defn test-invariant [self] (.assertEqual self invariant 7)))\n")
    (.write-text (/ root "GUIDELINES.md") "Keep edits focused. Return a sentence grounded in the change and a score from 1 to 10.\n")
    (.write-text (/ root "TODO.md") (+ "- [ ] " objective "\n"))
    (git root "add" ".")
    (git root "-c" "user.name=Test" "-c" "user.email=test@progp.test" "commit" "-qm" "Seed fixture")
    (setv base (git root "rev-parse" "HEAD"))
    (with [_ (run-budget 1000000 180)
           checker (patch "project_agent.check_project" :side-effect check-fixture)]
      (setv parent (.get active) outer-deadline (+ (monotonic) (.time-left parent)))
      (try
        (setv report (experiment root base None objective invoke-worker (/ dir "run")
                       :branch "plans/native-budget"))
        (except [error Exception]
          (.fail case (+ "Public run-plan submission failed: " (repr error)))))
      (.assertEqual case (len menus) 1 "The normal project planner sent its menu.")
      (.assertTrue case checker.called "The submitted worker must run real fixture checks.")
      (.assertIs case (.get active) parent)
      (.assertAlmostEqual case (+ (monotonic) (.time-left parent)) outer-deadline :delta 0.1)))
  (.assertEqual case (.get report "status") "passed" (str (.get report "error")))
  (.assertTrue case observations "The submitted program must invoke a real coder worker.")
  (for [[child outer-left child-left tokens-left] observations]
    (.assertIsNot case child parent)
    (.assertIs case child.parent parent)
    (.assertIsInstance case tokens-left int)
    (.assertGreater case tokens-left 0)
    (.assertLessEqual case tokens-left 100000)
    (when (is-not seconds None)
      (.assertIsNotNone case child-left)
      (.assertGreater case child-left 0)
      (.assertLessEqual case child-left seconds)
      (.assertLessEqual case child-left outer-left)
      (if (< seconds 180)
        (.assertLess case child-left outer-left "A shorter requested deadline must reach the worker.")
        (.assertAlmostEqual case child-left outer-left :delta 0.1)))))

(defclass FixturePreflight [unittest.TestCase]
  (defn test-legacy-submission-through-recorded-provider [self]
    (exercise self None)
    None))

(defclass NativeCheckedPlanBudget [unittest.TestCase]
  (defn test-advertised-budget-reaches-real-worker [self]
    (for [seconds [25 600]]
      (with [_ (.subTest self :seconds seconds)]
        (exercise self seconds))))

  (defn test-legacy-fallback-only-on-denial [self]
    (setv legacy (.get (project-caps) "with-tokens") fallback-scopes [] body-scopes [])
    (.assertTrue self (callable legacy))
    (defn fallback []
      (.append fallback-scopes (.get active))
      "fallback")
    (defn body []
      (.append body-scopes (.get active))
      (with [_ (allocate 51)] None))
    (with [_ (run-budget 100 60)]
      (setv parent (.get active))
      (.assertEqual self (legacy 101 body fallback) "fallback")
      (.assertEqual self body-scopes [])
      (.assertEqual self fallback-scopes [parent])
      (with [_ (.assertRaises self InsufficientTokens)]
        (legacy 50 body fallback))
      (.assertEqual self fallback-scopes [parent])
      (.assertEqual self (len body-scopes) 1)
      (setv child (get body-scopes 0))
      (.assertIsNot self child parent)
      (.assertIs self child.parent parent))))

(defclass CheckedNestedDeadline [unittest.TestCase]
  (defn test_parent_recovers_unused_tokens_when_nested_body_fails [self]
    (setv caps (project-caps) seen [])
    (.assertTrue self (callable (.get caps "with-budget")) "Missing checked child wall-and-token scope.")
    (defn observe []
      (setv inner (.get active) outer inner.parent)
      (.append seen [(getattr inner "tokens") (+ inner.start inner.seconds)
                     (+ outer.start outer.seconds)])
      (.reserve inner 3)
      (.settle inner 3 {"input_tokens" 2 "output_tokens" 1})
      (raise (RuntimeError "fixture stopped")))
    (setv worker (compile-prog (read-prog "(defprog nested [] (with-budget 12 3 (fn [] (with-budget 7 60 (fn [] (observe))))))")
                               (| caps {"observe" observe})))
    (with [root (run-budget 20 60)]
      (with [_ (.assertRaisesRegex self RuntimeError "fixture stopped")]
        (worker))
      (.assertIs self (.get active) root)
      (.assertEqual self root.held 0)
      (.assertEqual self root.charged 3)
      (.assertEqual self ((get caps "remaining-tokens")) 17))
    (setv [[tokens inner-deadline outer-deadline]] seen)
    (.assertEqual self tokens 7)
    (.assertEqual self inner-deadline outer-deadline)))
