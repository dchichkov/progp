(import agent_forms [source-of])

(setv claim "Find the nearest common ancestor of two stored revisions."
      next-goal "Expose the shared ancestor through the revision inspection language."
      sample-test "(import unittest)
(import releases [open-store intern-revision!])

(defclass SharedAncestor [unittest.TestCase]
  (defn test-forks [self]
    (import releases)
    (.assertTrue self (hasattr releases \"common_ancestor\"))
    (setv store (open-store \":memory:\"))
    (.addCleanup self store.close)
    (defn branch [source parent] (intern-revision! store \"sample\" [] source parent))
    (setv root (branch \"a\" None) fork (branch \"b\" root)
          left (branch \"c\" fork) right (branch \"d\" fork))
    (.assertEqual self fork (releases.common-ancestor store left right))
    (.assertEqual self left (releases.common-ancestor store left left))
    (.assertIsNone self (releases.common-ancestor store right (branch \"e\" None)))))
"
      anchor "(defn evidence [store ident]"
      implementation "(defn common-ancestor [store left right]
  (setv ancestors (set (lineage store right)))
  (next (gfor ident (lineage store left) :if (in ident ancestors) ident) None))

")

(defn replay [plan test edit review]
  (defn reply [policy prompt]
    (setv contract (get (.splitlines prompt) 1))
    (for [[prefix form] [["Return (milestone" plan] ["Return (acceptance" test]
                         ["Return (edits" edit] ["Apply GUIDELINES.md" review]]]
      (when (.startswith contract prefix)
        (return {"fixture" True "source" (source-of form)})))
    (raise (ValueError "Unexpected fixture stage.")))
  reply)

(setv fixture (replay
  `(milestone ~claim ["releases.hy"] ~next-goal)
  `(acceptance "test_shared_ancestor.hy" ~sample-test)
  `(edits (replace "releases.hy" ~anchor ~(+ implementation anchor)))
  '(review "Reusing lineage keeps the fork-point rule visible in one expression." 8)))

(setv coder-test "(import unittest)
(import coder [coder])
(import programs [repository clamp-goal])

(defclass RepairEvidence [unittest.TestCase]
  (defn test-retry-with-all-failures [self]
    (setv prompts [] replies (iter [\"(max lower value)\" \"(min upper (max lower value))\"]))
    (defn propose [prompt] (.append prompts prompt) (next replies))
    (setv repo (coder (repository propose clamp-goal) clamp-goal))
    (.assertEqual self (get repo :failures) [])
    (.assertEqual self (len prompts) 2)
    (.assertIn self \"clamp(9, 0, 5)\" (get prompts 0))
    (.assertNotIn self \"clamp(8, 4, 4)\" (get prompts 0))
    (for [failure [\"clamp(9, 0, 5)\" \"clamp(8, 4, 4)\"]]
      (.assertIn self failure (get prompts 1)))))
"
      coder-fixture (replay
        '(milestone "Start repairs with one counterexample and send the full diagnosis on retry."
                    ["coder.arti" "agent_forms.hy" "programs.hy"]
                    "Let a coder request the previous attempt's source as evidence when repairing a retry.")
        `(acceptance "test_coder_retry.hy" ~coder-test)
        '(edits (replace "coder.arti" "  (until" "  (unless (satisfies? repo goal)
    (revise! repo goal (first-failure repo)))
  (until"))
        '(review "The first-failure clause shortens the first prompt while the existing loop still explains every failing case on retry." 8)))
