(import unittest)
(import pathlib [Path])
(import tempfile [TemporaryDirectory])
(import git_publish [git])
(import plan_project [project-goal project-repository])
(import plan_submission [check-program project-caps read-plan])
(import run_budget [active allocate run-budget])

(defclass CheckedPlanUsedTokens [unittest.TestCase]
  (defn test-follow-up-waits-for-settled-charge [self]
    (setv used (.get (project-caps) "used-tokens"))
    (.assertTrue self (callable used) "Checked project plans must expose (used-tokens).")
    (.assertIsNone self (used))
    (setv form (read-plan "(run-plan (defprog dispatch [repo charge follow goal] (if (= (used-tokens) 15) (follow repo goal) (charge repo goal))) coder coder (goal \"Run the follow-up only after the charge settles\" \"test_checked_plan_used_tokens\"))")
          dispatch (check-program (get form 1) True)
          events [])
    (defn charge [repo goal]
      (setv scope (.get active))
      (if (not events)
        (do (.reserve scope 15) (.append events "reserved"))
        (do (.assertEqual self events ["reserved"] "A settled charge must select the follow-up worker.")
            (.settle scope 15 {"input_tokens" 10 "output_tokens" 5})
            (.append events "settled")))
      repo)
    (defn follow [repo goal]
      (.assertEqual self events ["reserved" "settled"] "A reservation must not select the follow-up worker.")
      (.append events "followed")
      repo)
    (with [scratch (TemporaryDirectory)]
      (setv root (/ (Path scratch) "repo") output (/ (Path scratch) "output"))
      (.mkdir root)
      (.mkdir output)
      (git root "init" "-q")
      (.write-text (/ root "README.md") "Checked token observation.\n")
      (git root "add" "README.md")
      (git root "-c" "user.name=Test" "-c" "user.email=test@progp.test" "commit" "-qm" "Seed")
      (setv repo (project-repository root "HEAD" output
                   (fn [policy prompt] (.fail self "The simulated workers must not call a model.")))
            goal (project-goal (str (get form 4 1))
                   (fn [candidate] (and (is candidate repo) (= events ["reserved" "settled" "followed"])))))
      (with [(run-budget 100 None)]
        (.assertEqual self (used) 0)
        (with [(allocate 40)]
          (with [(allocate 20)]
            (.assertIs self (dispatch repo charge follow goal) repo)
            (.assertEqual self events ["reserved"])
            (.assertEqual self (used) 0 "Outstanding reservations are not settled usage.")
            (.assertIs self (dispatch repo charge follow goal) repo)
            (.assertEqual self events ["reserved" "settled"])
            (.assertEqual self (used) 15))
          (.assertIs self (dispatch repo charge follow goal) repo)
          (.assertEqual self events ["reserved" "settled" "followed"]))
        (.assertEqual self (used) 15 "The parent must see the descendant charge exactly once.")))
    (.assertIsNone self (used))))