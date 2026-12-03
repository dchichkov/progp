(import json unittest project_agent)
(import pathlib [Path])
(import tempfile [TemporaryDirectory])
(import unittest.mock [patch])
(import project_fixture [check-fixture replay])

(setv first-edit "(edits (replace \"retry_left.hy\" \"[] 1)\" \"[] 10)\") (replace \"retry_right.hy\" \"[] 2)\" \"[] 22)\"))"
      amendment "(amend (replace \"retry_left.hy\" \"[] 10)\" \"[] 11)\"))"
      fresh-edit "(edits (replace \"retry_left.hy\" \"[] 1)\" \"[] 11)\"))"
      forbidden-edit "(amend (replace \"retry_left.hy\" \"[] 10)\" \"[] 11)\") (replace \"test_retry_frozen.hy\" \"[11 22]\" \"[11 (+ 20 2)]\"))")

(defclass AmendRetryTest [unittest.TestCase]
  (defn test_amendment_preserves_the_other_file [self]
    (.exercise-retry self "amend" amendment 22))

  (defn test_fresh_retry_starts_from_base [self]
    (.exercise-retry self "fresh" fresh-edit 2))

  (defn test_amendment_cannot_edit_frozen_test [self]
    (.exercise-retry self "frozen" forbidden-edit 22))

  (defn exercise-retry [self mode second-edit right-value]
    (with [folder (TemporaryDirectory)]
      (setv root (/ (Path folder) "project") out (/ (Path folder) "run")
            git project_agent.git contracts []
            frozen (+ "(import unittest retry_left retry_right)\n"
                      "(defclass Frozen [unittest.TestCase]\n"
                      "  (defn test_values [self]\n"
                      f"    (.assertEqual self [(retry_left.value) (retry_right.value)] [11 {right-value}])))\n"))
      (.mkdir root)
      (git root "init" "-q")
      (for [[name source] [["retry_left.hy" "(defn value [] 1)\n(defn label [] \"left\")\n"]
                           ["retry_right.hy" "(defn value [] 2)\n(defn label [] \"right\")\n"]
                           ["test_retry_existing.hy" (+ "(import unittest retry_left retry_right)\n"
                              "(defclass Existing [unittest.TestCase]\n"
                              "  (defn test_labels [self]\n"
                              "    (.assertEqual self [(retry_left.label) (retry_right.label)] [\"left\" \"right\"])))\n")]
                           ["GUIDELINES.md" "Judge whether the patch preserves existing behavior.\n"]]]
        (.write-text (/ root name) source :encoding "utf-8"))
      (git root "add" ".")
      (git root "-c" "user.name=Fixture" "-c" "user.email=fixture@example.test" "commit" "-qm" "Pinned retry fixture")
      (setv base (git root "rev-parse" "HEAD")
            other-reply (replay
              '(milestone "Set the fixture values without changing its labels." ["retry_left.hy" "retry_right.hy"] "Check another fixture invariant.")
              `(acceptance "test_retry_frozen.hy" ~frozen)
              '(edits)
              '(review "The patch changes the values without touching the labels." 8)))
      (defn invoke [policy prompt]
        (setv contract (get (.splitlines prompt) 1))
        (when (and (in "(edits" contract) (in "(replace" contract))
          (.append contracts contract)
          (.assertIn self (if (= (len contracts) 1) "(edit-budget :remaining 12)"
                              "(edit-budget :remaining 12 :amend-remaining 10)") contract)
          (.assertLessEqual self (len contracts) 2 "A retry must not buy a third proposal.")
          (when (and (= (len contracts) 2) (!= mode "fresh"))
            (.assertIn self "(amend" contract "The retry must advertise how to repair the failed candidate without resending both files."))
          (return {"fixture" True "source" (if (= (len contracts) 1) first-edit second-edit)}))
        (other-reply policy prompt))
      (try
        (with [_ (patch "project_agent.check_project" :side-effect check-fixture)]
          (project_agent.experiment root "HEAD" ["GUIDELINES.md"] "Repair the fixture values." invoke out
            :branch (if (= mode "frozen") None "retry-verified")))
        (except [ValueError]
          (when (!= mode "frozen") (raise)))
        (finally
          (when (and (!= mode "fresh") (>= (len contracts) 2))
            (.assertIn self "(amend" (get contracts 1) "The retry prompt must expose the amendment form."))))
      (.assertEqual self (len contracts) 2)
      (setv report-path (/ out "report.json"))
      (.assertTrue self (.is-file report-path) "The experiment must report the retry outcome.")
      (setv report (json.loads (.read-text report-path :encoding "utf-8"))
            attempts (get report "attempts"))
      (.assertEqual self (len attempts) 2)
      (.assertEqual self (get report "baseline" "tests") 1)
      (.assertIs self (get report "baseline" "passed") True)
      (.assertEqual self (get report "red" "tests") 1)
      (.assertEqual self (get attempts 0 "acceptance" "tests") 1)
      (.assertIs self (get attempts 0 "acceptance" "failed") True)
      (.assertEqual self (git root "rev-parse" "HEAD") base)
      (if (= mode "frozen")
        (do
          (.assertIn self "rejected" (get attempts 1) "An amendment cannot edit the frozen acceptance test.")
          (.assertNotIn self "acceptance" (get attempts 1)))
        (do
          (for [check ["acceptance" "regressions"]]
            (.assertIs self (get attempts 1 check "passed") True)
            (.assertEqual self (get attempts 1 check "tests") 1))
          (.assertIn self "(defn value [] 11)" (git root "show" "retry-verified:retry_left.hy"))
          (.assertIn self f"(defn value [] {right-value})" (git root "show" "retry-verified:retry_right.hy"))
          (.assertEqual self (.strip (git root "show" "retry-verified:test_retry_frozen.hy")) (.strip frozen)))))))
