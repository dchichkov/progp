(import unittest)
(import agent_forms [source-of])
(import plan_submission [check-program interface read-plan validate-plan])

(setv template '(defprog repair [repo worker goal]
                  (let [marker '(hole "repair")] (hole "repair")))
      args '[coder (goal "Repair the reading" "test_reading")])

(defn submission [definition expression]
  `(run-plan (fill-hole ~definition "repair" ~expression) ~@args))

(defclass CheckedPlanNamedHole [unittest.TestCase]
  (defn test-filled-plan-runs-the-worker-and-preserves-quoted-data [self]
    (setv form (submission template '(worker repo goal))
          expected `(run-plan (defprog repair [repo worker goal]
                                (let [marker '(hole "repair")] (worker repo goal))) ~@args)
          calls [])
    (.assertIn self "(fill-hole " (source-of interface))
    (.assertEqual self (validate-plan form) expected)
    (for [reply [form `(reply ~form) `(search-reply ~form)]]
      (.assertEqual self (read-plan (source-of reply)) expected))
    (defn worker [repo goal] (.append calls [repo goal]) repo)
    (setv run (check-program (get (read-plan (source-of form)) 1) True))
    (.assertEqual self (run "project" worker "repair") "project")
    (.assertEqual self calls [["project" "repair"]]))

  (defn test-agent-definition-fills-through-the-same-reader [self]
    (setv body '(defagent repair [repo worker goal] (hole "repair") repo)
          expected `(run-plan (defagent repair [repo worker goal] (worker repo goal) repo) ~@args))
    (.assertEqual self (read-plan (source-of (submission body '(worker repo goal)))) expected))

  (defn test-rejects-missing-ambiguous-and-invalid-replacements [self]
    (for [[definition replacement] [
          ['(defprog p [repo worker goal] '(hole "repair")) '(worker repo goal)]
          ['(defprog p [repo worker goal] (hole "repair") (hole "repair")) '(worker repo goal)]
          [template 'worker]
          [template '(unknown-operation repo)]]]
      (with [_ (.subTest self :definition definition :replacement replacement)
             _ (.assertRaises self ValueError)]
        (read-plan (source-of (submission definition replacement)))))))
