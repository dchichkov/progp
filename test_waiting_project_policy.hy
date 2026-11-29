(import os unittest)
(import inspect [signature])
(import operator [getitem lt])
(import pathlib [Path])
(import tempfile [TemporaryDirectory])
(import unittest.mock [patch])

(import git_publish [git])
(import harness_evolution [familiar fixture-model repair-project])
(import prog_eval [Need Suspension compile-prog read-prog start])
(import project_agent [experiment review-policy])
(import test_project_need [check-fixture check-stages checks])

(defclass TestProjectReviewTrial [unittest.TestCase]
  (defn test_review_waits_for_a_checked_verdict_before_publishing [self]
    (.assertIn self "on_request" (. (signature experiment) parameters)
      "experiment must let an operator resume a live checked review trial")
    (setv scratch-dir (TemporaryDirectory)
          scratch (Path scratch-dir.name)
          repo (/ scratch "repo")
          trial (compile-prog (read-prog
            "(defprog trial [candidate review] (need \"review-trial\" candidate review))") {"need" Need})
          decide (compile-prog (read-prog
            "(defprog decide [candidate review] (trial candidate review))") {"trial" trial})
          judge (compile-prog (read-prog
            "(defprog judge [review minimum] (< minimum (get review \"score\")))")
            {"<" lt "get" getitem}))
    (.addCleanup self scratch-dir.cleanup)
    (for [context [(patch.dict os.environ {"XDG_STATE_HOME" (str (/ scratch "state"))})
                   (patch "project_agent.check_project" :side_effect check-fixture)]]
      (.start context)
      (.addCleanup self context.stop))
    (repair-project repo "value.hy" "x")
    (setv token (.set review-policy decide))
    (.addCleanup self review-policy.reset token)
    (for [[branch minimum approved] [["approved" 0 True] ["declined" 10 False]]]
      (with [(.subTest self :branch branch)]
        (setv out (/ scratch branch) seen [])
        (defn handle [pending]
          (.assertIsInstance self pending Suspension)
          (.assertTrue self pending.pending)
          (.assertEqual self pending.request.name "review-trial")
          (.assertEqual self (check-stages out) checks)
          (.assertFalse self (git repo "branch" "--list" branch))
          (.assertEqual self (len pending.request.args) 2)
          (setv [candidate review] pending.request.args
                verdict (start judge review minimum))
          (.assertIs self verdict approved)
          (.append seen #(candidate review))
          (setv next-state (pending.resume verdict))
          (.assertFalse self pending.pending)
          next-state)
        (setv report (experiment repo "main" None familiar (fixture-model "value.hy" "x")
                       out :branch branch :on-request handle))
        (.assertEqual self (len seen) 1 (repr report))
        (setv [candidate review] (get seen 0))
        (.assertEqual self review (.get report "review"))
        (.assertEqual self (.get report "status") (if approved "passed" "failed") (repr report))
        (.assertIs self (bool (git repo "branch" "--list" branch)) approved)
        (when approved
          (.assertEqual self (.encode candidate) (.read-bytes (/ out "change.patch"))))))))