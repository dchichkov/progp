(import json unittest project_agent)

(defclass ProjectPromptTest [unittest.TestCase]
  (defn test-pinned-readme-is-sent-once [self]
    (self.assertTrue (callable (getattr project_agent "ask" None)))
    (setv prompts [] path "README.md" text (* "README payload! " 3520)
          edit-context {"acceptance" "Frozen acceptance source" "failure" "Expected a failing assertion" "previous_attempts" [{"rejected" "Replacement did not match"}]}
          context (| edit-context {"documents" {path text} "sources" {path text}}))
    (defn record [#* args #** kwargs]
      (for [value (+ (list args) (list (.values kwargs)))]
        (when (and (isinstance value str) (.startswith value project_agent.syntax))
          (.append prompts value)))
      {"source" "(edits (create \"example.hy\" \"None\"))" "subscription" True "input_tokens" 1 "output_tokens" 1})
    (setv run {:confirm-tokens project_agent.default-context-tokens :invoke record :report {"requests" []}} contract "Return (edits ...).")
    (try (project_agent.ask run "edit" contract context)
         (except [error ValueError] (self.fail (+ "Duplicate pinned README should fit: " (str error)))))
    (self.assertEqual (len prompts) 1)
    (setv prompt (get prompts 0) payload (json.loads (get (.split prompt "\n" 2) 2)))
    (self.assertEqual (.count prompt text) 1)
    (for [section ["documents" "sources"]]
      (self.assertIn section payload)
      (self.assertIn path (get payload section)))
    (for [[key value] (.items edit-context)]
      (self.assertEqual (.get payload key) value))
    (setv distinct (| context {"sources" {path (* "Distinct source!" 3520)}}))
    (project_agent.ask run "edit" contract distinct)
    (self.assertGreater (len (.encode (get prompts 1))) (* 96 1024))
    (self.assertIn text (get prompts 1))
    (self.assertIn (get distinct "sources" path) (get prompts 1))
    (setv (get run :context-tokens) 32768 (get run :confirm-tokens) 32000)
    (with [(self.assertRaisesRegex project_agent.ProjectContextError "32768 tokens")]
      (project_agent.ask run "edit" contract distinct))
    (self.assertEqual (len prompts) 2)))
