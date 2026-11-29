(import json unittest hy)
(import hy.models [Expression List Dict Tuple String])
(import pathlib [Path])
(import tempfile [TemporaryDirectory])
(import unittest.mock [patch])
(import agent_forms [source-of])
(import project_agent [experiment git])
(import project_fixture [check-fixture replay])

(setv good "coder_context.py" bad "coder_context.hy" other "other_context.hy"
      old "VALUE = 'draft'\n" new "VALUE = 'pinned'\n"
      witness "(import unittest coder_context)\n(defclass PinnedValue [unittest.TestCase]\n  (defn test-value [self]\n    (.assertEqual self coder_context.VALUE \"pinned\")))\n"
      regression "(import unittest coder_context)\n(defclass StableKind [unittest.TestCase]\n  (defn test-kind [self]\n    (.assertEqual self coder_context.KIND \"fixture\")))\n")

(defn milestone-for [path]
  `(milestone "Return the pinned fixture value." [~path] "Keep the context kind unchanged."))

(defn make-fixture [folder]
  (setv root (/ (Path folder) "repo"))
  (.mkdir root)
  (git root "init" "--quiet")
  (git root "config" "user.name" "Project Fixture")
  (git root "config" "user.email" "fixture@progp.test")
  (.write-text (/ root "README.md") "A fixture for project context selection.\n")
  (.write-text (/ root good) (+ old "KIND = 'fixture'\n"))
  (.write-text (/ root "test_stable_kind.hy") regression)
  (git root "add" "--" "README.md" good "test_stable_kind.hy")
  (git root "-c" "commit.gpgSign=false" "commit" "--quiet" "-m" "Pinned fixture")
  (setv base (git root "rev-parse" "HEAD"))
  (for [name [bad other]]
    (.write-text (/ root name) "; This file exists only after the pin.\n"))
  (git root "add" "--" bad other)
  (git root "-c" "commit.gpgSign=false" "commit" "--quiet" "-m" "Later context names")
  [root base])

(defn run-case [test root base branch choices]
  (setv out (/ root.parent branch) report-path (/ out "report.json")
        prompts [] before-plan [] before-test []
        reply (replay (milestone-for good)
                 `(acceptance "test_pinned_value.hy" ~witness)
                 `(edits (replace ~good ~old ~new))
                 '(review "Change only the fixture value." 8)))
  (with [checker (patch "project_agent.check_project" :side-effect check-fixture)]
    (defn invoke [policy prompt]
      (setv stage (get (.splitlines prompt) 1))
      (cond
        (.startswith stage "Return (acceptance")
        (do (.append before-test checker.call-count) (reply policy prompt))
        (.startswith stage #("Large context." "Return (edits" "Apply GUIDELINES.md"))
        (reply policy prompt)
        True
        (do
          (setv i (len prompts))
          (.append prompts prompt)
          (.append before-plan checker.call-count)
          (.assertLess test i (len choices) "Unexpected extra planning request")
          {"fixture" True "source" (source-of (milestone-for (get choices i)))})))
    (try
      (experiment root base ["README.md"] "Repair the pinned fixture value." invoke out :branch branch)
      (except [err ValueError] (.assertTrue test (.is-file report-path) (str err))))
    (setv ci-count checker.call-count))
  (.assertTrue test (.is-file report-path))
  (.assertTrue test (.is-file (/ out "activity.sqlite3")))
  {"report" (json.loads (.read-text report-path)) "out" out "prompts" prompts
   "before-plan" before-plan "before-test" before-test "ci-count" ci-count})

(defn names-rejection? [prompt path]
  (defn names-path? [node]
    (cond
      (isinstance node String) (= (str node) path)
      (and (isinstance node Expression) node (= (str (get node 0)) "milestone")) False
      (isinstance node #(Expression List Dict Tuple)) (any (gfor child node (names-path? child)))
      True False))
  (defn in-lisp? [text]
    (for [[i ch] (enumerate text)]
      (when (= ch "(")
        (setv form (try (hy.read (cut text i None)) (except [Exception] None)))
        (when (and (isinstance form Expression) form
                   (any (gfor cue ["reject" "unknown" "invalid" "untracked" "missing" "error" "correct"]
                          (in cue (.lower (str (get form 0))))))
                   (names-path? form))
          (return True))))
    False)
  (defn scan [node]
    (cond
      (isinstance node str) (in-lisp? node)
      (isinstance node dict) (any (gfor child (.values node) (scan child)))
      (isinstance node list) (any (gfor child node (scan child)))
      True False))
  (or (in-lisp? prompt)
      (scan (try (json.loads (get (.split prompt "\n" 2) 2)) (except [Exception] None)))))

(defn published-tree [test root base branch result plan-count]
  (setv report (get result "report") ref (+ "refs/heads/" branch)
        attempts (.get report "attempts" []))
  (.assertEqual test (.get report "status") "passed" (.get report "error"))
  (.assertEqual test (.get report "base") base)
  (.assertEqual test (.get (.get report "milestone" {}) "files") [good])
  (.assertEqual test (len (get result "prompts")) plan-count)
  (.assertEqual test (len (get result "before-test")) 1)
  (.assertEqual test (get result "before-plan") (* (get result "before-test") plan-count)
                "Planning must not rerun baseline CI")
  (.assertEqual test (len attempts) 1)
  (for [check [(.get report "baseline" {}) (.get (get attempts 0) "acceptance" {})
               (.get (get attempts 0) "regressions" {})]]
    (.assertTrue test (.get check "passed"))
    (.assertEqual test (.get check "tests") 1))
  (.assertTrue test (.get (.get report "red" {}) "failed"))
  (.assertEqual test (.get (.get report "red" {}) "tests") 1)
  (.assertEqual test (git root "branch" "--list" "--format=%(refname)" branch) ref)
  (.assertEqual test (git root "rev-parse" (+ ref "^")) base)
  (.assertIn test "\ngpgsig " (git root "cat-file" "commit" ref))
  (.assertEqual test (git root "show" (+ ref ":" good)) (.strip (+ new "KIND = 'fixture'\n")))
  (git root "rev-parse" (+ ref "^{tree}")))

(defclass FixturePreflight [unittest.TestCase]
  (defn test-valid-first [self]
    (with [folder (TemporaryDirectory)]
      (setv [root base] (make-fixture folder))
      (published-tree self root base "control" (run-case self root base "control" [good]) 1))))

(defclass MilestoneCorrection [unittest.TestCase]
  (defn test-one-correction-against-the-pin [self]
    (with [folder (TemporaryDirectory)]
      (setv [root base] (make-fixture folder)
            fixed (run-case self root base "corrected" [bad good]))
      (.assertEqual self (len (get fixed "prompts")) 2
                    "An untracked milestone path must get exactly one correction request")
      (.assertTrue self (names-rejection? (get fixed "prompts" 1) bad)
                   "The correction must name coder_context.hy in structured Lisp rejection evidence")
      (setv fixed-tree (published-tree self root base "corrected" fixed 2)
            valid (run-case self root base "control" [good]))
      (.assertEqual self fixed-tree (published-tree self root base "control" valid 1))
      (setv failed (run-case self root base "exhausted" [bad other]) report (get failed "report"))
      (.assertEqual self (.get report "status") "failed")
      (.assertTrue self (.get report "error"))
      (.assertEqual self (.get report "base") base)
      (.assertEqual self (len (get failed "prompts")) 2)
      (.assertEqual self (get failed "before-plan") (* [(get failed "ci-count")] 2))
      (.assertEqual self (get failed "before-test") [])
      (.assertEqual self (.get report "attempts") [])
      (.assertFalse self (.exists (/ (get failed "out") "change.patch")))
      (.assertEqual self (git root "branch" "--list" "exhausted") ""))))
