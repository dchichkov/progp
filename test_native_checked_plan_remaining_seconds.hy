(import unittest)
(import pathlib [Path])
(import tempfile [TemporaryDirectory])
(import unittest.mock [patch])
(import git_publish [git])
(import plan_submission [project-caps])
(import project_agent [experiment])
(import project_fixture [check-fixture replay])
(import run_budget :as rb)

(setv objective "Set the fixture flag without changing the invariant.")

(defn checked-observer [case]
  (setv observe (.get (project-caps) "remaining-seconds"))
  (.assertTrue case (callable observe) "Checked project plans must expose (remaining-seconds).")
  observe)

(defn observe-seconds [case observe]
  (try (observe)
    (except [error Exception]
      (.fail case (+ "Deadline observation raised: " (repr error))))))

(defn exercise [case use-observation]
  (setv now [100] menus [] worker-scopes []
        observation "(remaining-seconds)"
        initial (if use-observation observation "180")
        shortened (if use-observation observation "25")
        restored (if use-observation observation "173")
        plan (+ "(run-plan (defprog dispatch [repo worker target] "
                "(let [initial " initial " candidate "
                "(with-budget 240000 25 (fn [] "
                "(with-tokens (if (= " shortened " 25) 100000 200000) "
                "(fn [] (worker repo target)))))] "
                "(if (= initial 180) "
                "(if (= " restored " 173) candidate (with-tokens 1000001 (fn [] candidate))) "
                "(with-tokens 1000001 (fn [] candidate))))) "
                "coder (goal \"Set the fixture flag.\" \"test_native_remaining_flag\"))")
        worker-reply (replay
          '(milestone "Set the fixture flag." ["fixture_flag.hy"] "Keep the invariant unchanged.")
          '(acceptance "test_native_remaining_flag.hy" "(import unittest)\n(import fixture_flag [flag])\n(defclass Flag [unittest.TestCase]\n  (defn test-flag [self] (.assertEqual self flag 1)))\n")
          '(edits (replace "fixture_flag.hy" "(setv flag 0)" "(setv flag 1)"))
          '(review "The edit changes only the fixture flag." 8)))
  (defn provider [policy prompt]
    (when (.startswith (get (.splitlines prompt) 1) "Return (milestone")
      (when (not menus)
        (.append menus prompt)
        (return {"fixture" True "source" plan "usage" {"input_tokens" 0 "output_tokens" 0}}))
      (setv scope (.get rb.active))
      (.append worker-scopes [scope (.time-left scope)])
      (setv (get now 0) 107))
    (setv reply (worker-reply policy prompt)
          (get reply "usage") {"input_tokens" 0 "output_tokens" 0})
    reply)
  (with [scratch (TemporaryDirectory)]
    (setv dir (Path scratch) root (/ dir "repo"))
    (.mkdir root)
    (git root "init" "-q")
    (.write-text (/ root "fixture_flag.hy") "(setv flag 0)\n(setv invariant 7)\n")
    (.write-text (/ root "test_native_remaining_baseline.hy") "(import unittest)\n(import fixture_flag [invariant])\n(defclass Baseline [unittest.TestCase]\n  (defn test-invariant [self] (.assertEqual self invariant 7)))\n")
    (.write-text (/ root "GUIDELINES.md") "Keep edits focused. Return a sentence grounded in the change and a score from 1 to 10.\n")
    (.write-text (/ root "TODO.md") (+ "- [ ] " objective "\n"))
    (git root "add" ".")
    (git root "-c" "user.name=Test" "-c" "user.email=test@progp.test" "commit" "-qm" "Seed fixture")
    (setv base (git root "rev-parse" "HEAD"))
    (with [_ (patch.object rb "monotonic" (fn [] (get now 0)))
           parent (rb.run-budget 1000000 180)
           checker (patch "project_agent.check_project" :side-effect check-fixture)]
      (try
        (setv report (experiment root base None objective provider (/ dir "run")
                       :branch "plans/native-remaining-seconds"))
        (except [error Exception]
          (.fail case (+ "Checked run-plan failed: " (repr error)))))
      (.assertEqual case (len menus) 1 "The normal planner must send its menu.")
      (when use-observation
        (.assertIn case observation (get menus 0) "The planner menu must advertise the observation."))
      (.assertEqual case (.get report "status") "passed"
        (+ "The plan must return the repaired project after seeing the parent deadline again: "
           (str (.get report "error"))))
      (.assertTrue case checker.called "The worker must run real fixture checks.")
      (.assertTrue case worker-scopes "The checked plan must invoke the coder worker.")
      (setv [worker left] (get worker-scopes 0))
      (.assertEqual case left 25 "The worker must inherit the shortened deadline.")
      (.assertIs case worker.parent.parent parent)
      (.assertEqual case worker.tokens 100000 "The short deadline must select 100000 tokens, not 200000.")
      (.assertIs case (.get rb.active) parent)
      (.assertEqual case (.time-left parent) 173))))

(defclass FixturePreflight [unittest.TestCase]
  (defn test-checked-plan-with-literal-times [self]
    (exercise self False)))

(defclass NativeCheckedPlanRemainingSeconds [unittest.TestCase]
  (defn test-checked-plan-selects-worker-budget-and-sees-restored-deadline [self]
    (checked-observer self)
    (exercise self True))

  (defn test-no-deadline-is-none [self]
    (setv observe (checked-observer self))
    (with [_ (patch.object rb "monotonic" (fn [] 100))]
      (.assertIsNone self (observe-seconds self observe))
      (with [_ (rb.run-budget 20 None)]
        (.assertIsNone self (observe-seconds self observe)))))

  (defn test-expiry-observation-and-enforcement-are-distinct [self]
    (setv observe (checked-observer self) now [100])
    (with [_ (patch.object rb "monotonic" (fn [] (get now 0)))
           _ (rb.run-budget 20 30)]
      (with [_ (rb.allocate 10 :seconds 5)]
        (setv (get now 0) 104)
        (.assertEqual self (observe-seconds self observe) 1)
        (.assertEqual self (rb.time-limit) 1)
        (for [instant [105 108]]
          (setv (get now 0) instant)
          (.assertEqual self (observe-seconds self observe) 0)
          (with [_ (.assertRaises self ValueError)] (rb.time-limit))))
      (.assertEqual self (observe-seconds self observe) 22))))
