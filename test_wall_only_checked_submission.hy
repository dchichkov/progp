(import json)
(import unittest)
(import unittest.mock [patch])
(import pathlib [Path])
(import tempfile [TemporaryDirectory])
(import git_publish [git])
(import plan_submission [project-caps])
(import project_agent [experiment])
(import project_fixture [check-fixture replay])
(import run_budget [active run-budget])

(defclass WallOnlyCheckedSubmission [unittest.TestCase]
  (defn test-dispatch-after-descendant-settlement [self]
    (for [[settled bounded-child] [[15 False] [14 False] [15 True]]]
      (with [_ (.subTest self :settled settled :bounded_child bounded-child)]
        (._check-dispatch-after-descendant-settlement self settled bounded-child))))

  (defn _check-dispatch-after-descendant-settlement [self settled bounded-child]
    (setv used (.get (project-caps) "used-tokens"))
    (.assertTrue self (callable used) "Checked plans must expose (used-tokens).")
    (setv first-call (if bounded-child
                       "(with-tokens 1000000 (fn [] (charge repo initial)))"
                       "(charge repo initial)")
          submission (+ "(run-plan (defprog dispatch [repo charge follow initial final] (if (= (used-tokens) 0) (let [candidate "
                        first-call
                        "] (if (= (used-tokens) 15) (follow candidate final) candidate)) repo)) coder coder (goal \"Set the first fixture flag.\" \"test_usage_fixture_first\") (goal \"Set the follow-up fixture flag.\" \"test_usage_fixture_follow\"))")
          initial-reply (replay
            '(milestone "Set the first fixture flag." ["fixture_flags.hy"] "Keep the first flag set.")
            '(acceptance "test_usage_fixture_first.hy" "(import unittest)\n(import fixture_flags [first-flag])\n(defclass FirstFlag [unittest.TestCase]\n  (defn test-first [self] (.assertEqual self first-flag 1)))\n")
            '(edits (replace "fixture_flags.hy" "(setv first-flag 0)" "(setv first-flag 1)"))
            '(review "The edit changes only the first flag." 8))
          follow-reply (replay
            '(milestone "Set the follow-up fixture flag." ["fixture_flags.hy"] "Keep both flags set.")
            '(acceptance "test_usage_fixture_follow.hy" "(import unittest)\n(import fixture_flags [first-flag follow-flag])\n(defclass FollowFlag [unittest.TestCase]\n  (defn test-both [self] (.assertEqual self [first-flag follow-flag] [1 1])))\n")
            '(edits (replace "fixture_flags.hy" "(setv follow-flag 0)" "(setv follow-flag 1)"))
            '(review "The follow-up keeps the first flag set." 8))
          events [] receipts [])
    (defn invoke [policy prompt]
      (setv following (bool receipts)
            contract (get (.splitlines prompt) 1)
            reply ((if following follow-reply initial-reply) policy prompt)
            charge (and (not following) (.startswith contract "Apply GUIDELINES.md")))
      (when (.startswith contract "Return (milestone")
        (setv worker-budget (.get active))
        (if (and bounded-child (not following))
          (do
            (.assertIsNot self worker-budget parent "The first worker must use a distinct child budget.")
            (.assertIs self worker-budget.parent parent "The child must allocate from the wall-only root."))
          (.assertIs self worker-budget parent "The worker must run directly in the wall-only root."))
        (.append events [(if following "follow" "first") (used)]))
      (when charge
        (.append events ["in flight" (used)])
        (.append receipts True))
      (setv (get reply "usage") {"input_tokens" (if charge 10 0) "output_tokens" (if charge (- settled 10) 0)})
      reply)
    (with [scratch (TemporaryDirectory)]
      (setv root (/ (Path scratch) "repo"))
      (.mkdir root)
      (git root "init" "-q")
      (.write-text (/ root "fixture_flags.hy") "(setv first-flag 0)\n(setv follow-flag 0)\n(setv invariant 7)\n")
      (.write-text (/ root "test_usage_fixture_baseline.hy") "(import unittest)\n(import fixture_flags [invariant])\n(defclass Baseline [unittest.TestCase]\n  (defn test-invariant [self] (.assertEqual self invariant 7)))\n")
      (.write-text (/ root "GUIDELINES.md") "Keep edits focused. Return a sentence grounded in the change and a score from 1 to 10.\n")
      (.write-text (/ root "TODO.md") "- [ ] Set both fixture flags without changing the invariant.\n")
      (git root "add" ".")
      (git root "-c" "user.name=Test" "-c" "user.email=test@progp.test" "commit" "-qm" "Seed fixture")
      (setv base (git root "rev-parse" "HEAD") report {} failure None
            run-dir (/ (Path scratch) "run") branch "plans/wall-only-usage")
      (with [_ (run-budget None 60)
             checker (patch "project_agent.check_project" :side-effect check-fixture)]
        (setv parent (.get active))
        ;; A pending hold of 15 must not look like the receipt of 15.
        (.reserve parent 15)
        (try
          (.assertEqual self (used) 0 "The parent reservation is not settled usage.")
          (try
            (setv report (experiment root base None "Set both fixture flags in order." invoke
                           run-dir :submission submission :branch branch))
            (except [error Exception] (setv failure (repr error))))
          (finally
            (setv total (used))
            (.settle parent 15 {"input_tokens" 0 "output_tokens" 0}))))
      (setv diagnostic (str (or failure (.get report "error") events)))
      (.assertEqual self (cut events 0 2) [["first" 0] ["in flight" 0]] diagnostic)
      (.assertEqual self total settled (+ "The wall-only parent must count the settled descendant receipt exactly once. " diagnostic))
      (.assertTrue self (any (gfor call checker.call_args_list (in "test_usage_fixture_first" (str call))))
        "The first worker must run its acceptance module in every trial.")
      (when (= settled 14)
        (.assertEqual self events [["first" 0] ["in flight" 0]] diagnostic)
        (.assertEqual self (git root "branch" "--list" branch) "" diagnostic)
        ;; The publication gate reports the missing module generically and can raise after saving.
        (setv saved-reports (gfor path (.rglob run-dir "*.json") (json.loads (.read-text path))))
        (.assertTrue self
          (any (gfor saved saved-reports
            (and (isinstance saved dict) (in "status" saved)
                 (!= (get saved "status") "passed")
                 (= (.get saved "error") "Returned revision is missing a declared acceptance module."))))
          (+ "Expected a saved publication failure for the missing follow-up acceptance module. " diagnostic))
        (return None))
      (.assertIsNone self failure)
      (.assertEqual self events [["first" 0] ["in flight" 0] ["follow" 15]])
      (.assertEqual self (.get report "status") "passed" diagnostic)
      (.assertTrue self (any (gfor call checker.call_args_list (in "test_usage_fixture_follow" (str call))))
        "The experiment must run the declared follow-up acceptance module.")
      (setv returned (.get report "returned_repository"))
      (.assertIsInstance self returned dict)
      (setv tip (get returned "commit") checkout (Path (get returned "root")))
      (.assertNotEqual self tip base)
      (.assertEqual self (.splitlines (git checkout "show" (+ tip ":fixture_flags.hy")))
        ["(setv first-flag 1)" "(setv follow-flag 1)" "(setv invariant 7)"]))))
