(import json unittest)
(import project_agent :as pa)

(setv hard 16000)

(defn run-with [backend]
  {:invoke backend :report {"requests" []}
   :context-tokens hard :confirm-tokens hard})

(defclass EditContextFallbackTests [unittest.TestCase]
  (defn test-edit-reads-original-through-index [self]
    (setv signature "(defn pinned []"
          pinned "  :actual-pinned-line)"
          source (+ (* "; valid Hy padding\n" 4000) signature "\n" pinned "\n")
          calls [])
    (defn backend [policy prompt]
      (setv [protocol contract payload] (.split prompt "\n" 2)
            body (json.loads payload)
            info (pa.context-profile run (pa.ctx.context protocol contract body)))
      (self.assertLess (len (.encode prompt)) pa.prompt-limit)
      (self.assertLess (+ (get info "estimated_input_tokens") (get info "output_reserve")) hard)
      (.append calls body)
      (setv index (get body "sources" "pinned.hy"))
      (self.assertEqual (get body "sources" "README.md") {"same_as_document" "README.md"})
      (self.assertEqual (get index "definitions") [[4001 signature]])
      (if (= (len calls) 1)
        (do (self.assertNotIn pinned prompt)
            (setv line (get index "definitions" 0 0))
            {"source" f"(context-read \"sources\" \"pinned.hy\" {(+ line 1)} 1)" "fixture" True})
        (do (setv excerpt (get body "requested_excerpt"))
            (self.assertEqual (get excerpt "start") 4002)
            (self.assertEqual (get excerpt "text") pinned)
            {"source" "(done)" "fixture" True})))
    (setv run (run-with backend))
    (try
      (self.assertEqual
        (pa.ask run "edit" "Return (done)."
          {"milestone" "Read the pinned definition" "documents" {"README.md" "Short project rules."}
           "sources" {"README.md" "Short project rules." "pinned.hy" source}})
        '(done))
      (except [error pa.ProjectContextError]
        (self.fail (str error))))
    (self.assertEqual (len calls) 2))

  (defn test-unaffordable-non-source-context-is-not-sent [self]
    (defn backend [policy prompt]
      (self.fail "Oversized non-source context reached the provider."))
    (with [(self.assertRaisesRegex pa.ProjectContextError "request was not sent.*largest field: goal")]
      (pa.ask (run-with backend) "edit" "Return (done)."
        {"milestone" "Read the goal" "goal" (* "unaffordable " 20000)}))))

(when (= __name__ "__main__") (unittest.main))
