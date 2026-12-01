(import json unittest project_agent)
(import pathlib [Path])
(import tempfile [TemporaryDirectory])
(import unittest.mock [patch])
(import project_fixture [check-fixture replay])

(setv required-source "(defn value [] 1)\n(defn stable [] 4)\n"
      reason "Required file \"scope_required.hy\" is outside the selected edit scope; select it before retrying."
      blocker (+ "(blocked " (json.dumps reason) ")")
      malformed "(edits (replace \"scope_required.hy\" \"[] 1)\"))"
      regression "(edits (replace \"scope_required.hy\" \"[] 1)\" \"[] 7)\") (replace \"scope_required.hy\" \"[] 4)\" \"[] 5)\"))"
      repair "(edits (replace \"scope_required.hy\" \"[] 1)\" \"[] 7)\"))"
      frozen (+ "(import unittest scope_selected scope_required)\n"
                "(defclass Frozen [unittest.TestCase]\n"
                "  (defn test_shared_default [self]\n"
                "    (.assertEqual self [(scope_selected.value) (scope_required.value)] [7 7])))\n"))

(defn exercise [case mode]
  (with [folder (TemporaryDirectory)]
    (setv root (/ (Path folder) "project") out (/ (Path folder) "run")
          git project_agent.git replies [] branch "scope-verified"
          selected (if (= mode "blocked") "scope_selected.hy" "scope_required.hy"))
    (.mkdir root)
    (git root "init" "-q")
    (for [[name source] [["scope_required.hy" required-source]
                         ["scope_selected.hy" "(import scope_required)\n(defn value [] (scope_required.value))\n"]
                         ["test_scope_existing.hy" (+ "(import unittest scope_required)\n"
                            "(defclass Existing [unittest.TestCase]\n"
                            "  (defn test_stable [self]\n"
                            "    (.assertEqual self (scope_required.stable) 4)))\n")]
                         ["GUIDELINES.md" "Judge whether the patch preserves existing behavior.\n"]]]
      (.write-text (/ root name) source :encoding "utf-8"))
    (git root "add" ".")
    (git root "-c" "user.name=Fixture" "-c" "user.email=fixture@example.test" "commit" "-qm" "Pin scope fixture")
    (setv base (git root "rev-parse" "HEAD")
          fallback (replay `(milestone "Set the shared default to 7." [~selected] "Check another invariant.")
                           `(acceptance "test_scope_frozen.hy" ~frozen)
                           '(edits)
                           '(review "The shared default changes without changing the stable value." 8)))
    (defn invoke [policy prompt]
      (setv contract (get (.splitlines prompt) 1))
      (when (and (in "(edits" contract) (in "(replace" contract))
        (setv reply (cond (= mode "blocked") blocker
                          (= mode "malformed") malformed
                          (not replies) regression
                          True repair))
        (.append replies reply)
        (return {"fixture" True "source" reply}))
      (fallback policy prompt))
    (setv failure None result None)
    (try
      (with [_ (patch "project_agent.check_project" :side-effect check-fixture)]
        (setv result (project_agent.experiment root "HEAD" ["GUIDELINES.md"] "Repair the shared default." invoke out :branch branch)))
      (except [error ValueError] (setv failure error)))
    (.assertTrue case replies (str failure))
    (setv report-path (/ out "report.json"))
    (.assertTrue case (.is-file report-path) (str failure))
    (setv report (json.loads (.read-text report-path :encoding "utf-8"))
          attempts (get report "attempts")
          diagnostic (if (is-not failure None) (str failure)
                         (or (when (isinstance result dict) (.get result "error"))
                             (.get report "error"))))
    (.assertEqual case (get report "milestone" "files") [selected])
    (.assertEqual case (get report "baseline" "tests") 1)
    (.assertIs case (get report "baseline" "passed") True)
    (.assertEqual case (get report "red" "tests") 1)
    (.assertIs case (get report "red" "failed") True)
    (.assertEqual case (git root "rev-parse" "HEAD") base)
    (.assertEqual case (.read-text (/ root "scope_required.hy") :encoding "utf-8") required-source)
    (if (= mode "valid")
        (do
          (.assertIsNone case failure)
          (.assertEqual case replies [regression repair])
          (.assertEqual case (len attempts) 2)
          (for [attempt attempts]
            (.assertEqual case (get attempt "acceptance" "tests") 1)
            (.assertIs case (get attempt "acceptance" "passed") True)
            (.assertEqual case (get attempt "regressions" "tests") 1))
          (.assertIs case (get attempts 0 "regressions" "passed") False)
          (.assertIs case (get attempts 1 "regressions" "passed") True)
          (.assertTrue case (git root "branch" "--list" branch))
          (setv published (git root "show" (+ branch ":scope_required.hy")))
          (.assertIn case "(defn value [] 7)" published)
          (.assertIn case "(defn stable [] 4)" published))
        (do
          (.assertFalse case (git root "branch" "--list" branch))
          (for [attempt attempts]
            (.assertNotIn case "acceptance" attempt)
            (.assertNotIn case "scope_required.hy" (.get attempt "files" [])))))
    [diagnostic attempts replies]))

(defclass FixturePreflight [unittest.TestCase]
  (defn test_in_scope_repair_requires_regressions [self]
    (exercise self "valid"))

  (defn test_malformed_edit_still_rejects_before_ci [self]
    (setv [diagnostic attempts replies] (exercise self "malformed"))
    (.assertEqual self replies [malformed malformed])
    (.assertEqual self (len attempts) 2)
    (for [attempt attempts] (.assertIn self "rejected" attempt))
    (.assertIn self "Both edit proposals were rejected before CI." (str diagnostic))))

(defclass ProjectEditBlockerTest [unittest.TestCase]
  (defn test_caller_receives_the_exact_blocker [self]
    (setv [diagnostic _ replies] (exercise self "blocked"))
    (.assertEqual self (get replies 0) blocker)
    (.assertEqual self diagnostic reason)))
