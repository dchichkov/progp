(import json)

(setv claim "Find the nearest common ancestor of two stored revisions."
      next-goal "Expose the shared ancestor through the revision inspection language."
      sample-test "(import unittest)
(import releases [open-store intern-revision!])

(defclass SharedAncestor [unittest.TestCase]
  (defn test-forks [self]
    (import releases [common-ancestor])
    (setv store (open-store \":memory:\"))
    (.addCleanup self store.close)
    (defn branch [source parent] (intern-revision! store \"sample\" [] source parent))
    (setv root (branch \"a\" None) fork (branch \"b\" root)
          left (branch \"c\" fork) right (branch \"d\" fork))
    (.assertEqual self fork (common-ancestor store left right))
    (.assertEqual self left (common-ancestor store left left))
    (.assertIsNone self (common-ancestor store right (branch \"e\" None)))))
"
      anchor "(defn evidence [store ident]"
      implementation "(defn common-ancestor [store left right]
  (setv ancestors (set (lineage store right)))
  (next (gfor ident (lineage store left) :if (in ident ancestors) ident) None))

")

(defn fixture [policy prompt]
  (setv contract (get (.splitlines prompt) 1)
        reply (cond
          (.startswith contract "Return (milestone")
            f"(milestone {(json.dumps claim)} [\"releases.hy\"] {(json.dumps next-goal)})"
          (.startswith contract "Return (acceptance")
            f"(acceptance \"test_shared_ancestor.hy\" {(json.dumps sample-test)})"
          (.startswith contract "Return (edits")
            f"(edits (replace \"releases.hy\" {(json.dumps anchor)} {(json.dumps (+ implementation anchor))}))"
          (.startswith contract "Apply GUIDELINES.md")
            "(review \"Reusing lineage keeps the fork-point rule visible in one expression.\" 8)"
          True (raise (ValueError "Unexpected fixture stage."))))
  {"fixture" True "source" reply})
