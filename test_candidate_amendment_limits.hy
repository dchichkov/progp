(import json unittest)
(import pathlib [Path])
(import tempfile [TemporaryDirectory])
(import project_forms [edits read-response])

(defn step-edit [step]
  (+ "(replace \"selected.hy\" " (json.dumps f"(setv step {step})") " "
     (json.dumps f"(setv step {(+ step 1)})") ")"))

(defclass CandidateAmendmentLimitsTest [unittest.TestCase]
  (defn setUp [self]
    (setv directory (TemporaryDirectory))
    (self.addCleanup directory.cleanup)
    (setv self.root (Path directory.name)
          self.selected {"selected.hy" "(setv step 0)\n"})
    (.write-text (/ self.root "selected.hy") (get self.selected "selected.hy") :encoding "utf-8")
    (.write-text (/ self.root "unrelated.hy") "(setv unrelated 0)\n" :encoding "utf-8")
    ;; One creation and ten replacements make eleven operations on two paths.
    (setv self.prior
      (read-response (+ "(edits (create \"candidate.hy\" " (json.dumps "(setv candidate 1)\n") ") "
                        (.join " " (map step-edit (range 10))) ")") :project-edits True)))

  (defn amend [self changes]
    (edits (read-response (+ "(amend " changes ")") :project-edits True)
           self.root self.selected "test_candidate_amendment_limits.hy" :prior self.prior))

  (defn accept-amend [self changes]
    (try (self.amend changes)
         (except [error ValueError]
           (self.fail f"A valid twelve-operation candidate was rejected: {error}"))))

  (defn test_created_file_can_be_replaced_at_combined_limit [self]
    (setv pending (self.accept-amend "(replace \"candidate.hy\" \"(setv candidate 1)\" \"(setv candidate 2)\")"))
    (self.assertEqual (get pending "candidate.hy") "(setv candidate 2)\n")
    (self.assertEqual (get pending "selected.hy") "(setv step 10)\n"))

  (defn test_thirteenth_operation_is_rejected_even_on_a_selected_path [self]
    (self.assertEqual (get (self.accept-amend (step-edit 10)) "selected.hy") "(setv step 11)\n")
    (self.assertRaises ValueError self.amend (+ (step-edit 10) " " (step-edit 11))))

  (defn test_unrelated_existing_file_still_requires_selection [self]
    (self.assertRaises ValueError self.amend
      "(replace \"unrelated.hy\" \"(setv unrelated 0)\" \"(setv unrelated 1)\")")))
