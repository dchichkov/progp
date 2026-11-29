(import unittest)
(import pathlib [Path])
(import tempfile [TemporaryDirectory])
(import agent_forms [source-of])
(import git_publish [git])
(import plan_project [project-goal project-repository])
(import plan_submission [check-program interface project-caps read-plan])
(import run_budget [active run-budget])

(defclass CheckedPlanTokens [unittest.TestCase]
  (defn test-checked-plan-charges-and-refunds-tokens [self]
    (setv caps (project-caps))
    (for [name ["remaining-tokens" "with-tokens"]]
      (.assertTrue self (callable (.get caps name)) f"Missing checked project capability: {name}")
      (.assertIn self name (source-of interface)))
    (setv remaining (get caps "remaining-tokens")
          form (read-plan "(run-plan (defprog measure [repo worker goal] (with-tokens 40 (fn [] (with-tokens (remaining-tokens) (fn [] (worker repo goal)))))) coder (goal \"Verify checked token allocation\" \"test_checked_plan_tokens\"))")
          execute (check-program (get form 1) True)
          declaration (get form 3)
          goal (project-goal (str (get declaration 1)) (str (get declaration 2)))
          observed [])
    (defn worker [project bound-goal]
      (.assertIs self bound-goal goal)
      (.append observed (remaining))
      (setv child (.get active))
      (.reserve child 15)
      (.settle child 15 {"input_tokens" 10 "output_tokens" 5})
      (.append observed (remaining))
      project)
    (with [scratch (TemporaryDirectory)]
      (setv root (/ (Path scratch) "repo") output (/ (Path scratch) "output"))
      (.mkdir root)
      (.mkdir output)
      (git root "init" "-q")
      (.write-text (/ root "README.md") "Checked token allocation.\n")
      (git root "add" "README.md")
      (git root "-c" "user.name=Test" "-c" "user.email=test@progp.test" "commit" "-qm" "Seed")
      (setv repo (project-repository root "HEAD" output
                   (fn [policy prompt] (.fail self "The token witness must not call a model."))))
      (with [(run-budget 100 None)]
        (.assertEqual self (remaining) 100)
        (.assertIs self (execute repo worker goal) repo)
        (.assertEqual self observed [40 25])
        (.assertEqual self (remaining) 85)))))