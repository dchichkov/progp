(import json os.path unittest hy project_agent)
(import pathlib [Path])

(setv edit-reply "(edits (create \"cache_prefix_witness.hy\" \"None\"))"
      edit-contract "Return (edits ...)."
      pinned-fields ["documents" "sources"])

(defn record-edit [case documents sources goal failure]
  (case.assertTrue (callable (getattr project_agent "ask" None)))
  (setv prompts [] threshold project_agent.default-context-tokens)
  (defn record [#* args #** kwargs]
    (for [value (+ (list args) (list (.values kwargs)))]
      (when (and (isinstance value str) (.startswith value project_agent.syntax))
        (.append prompts value)))
    {"source" edit-reply "subscription" True "input_tokens" 1 "output_tokens" 1})
  (setv run {:invoke record :confirm-tokens threshold :context-tokens threshold
             :report {"requests" []}}
        context {"goal" goal "failure" failure "documents" documents "sources" sources})
  (setv result (project_agent.ask run "edit" edit-contract context))
  (case.assertEqual result (hy.read edit-reply))
  (case.assertEqual (len prompts) 1)
  (setv prompt (get prompts 0)
        payload (json.loads (get (.split prompt "\n" 2) 2))
        info (get run :report "requests" 0 "context"))
  (case.assertLess (+ (get info "estimated_input_tokens") (get info "output_reserve")) threshold)
  (for [field (+ pinned-fields ["goal" "failure"])]
    (case.assertEqual (.get payload field) (get context field) field))
  prompt)

(defn record-pair [case]
  (setv root (. (Path project_agent.__file__) parent))
  (defn members [names]
    (lfor name names [name (.read-text (/ root name) :encoding "utf-8")]))
  (setv documents (members ["TODO.md" "GUIDELINES.md"])
        sources (members ["coder_context.py" "test_project_prompt_dedup.hy"]))
  [(record-edit case (dict documents) (dict sources)
     "Keep the pinned résumé visible" "AssertionError: missing document")
   (record-edit case (dict (reversed documents)) (dict (reversed sources))
     "Keep the source excerpt visible" "AssertionError: missing source")])

(defn pinned-end [prompt]
  (setv [protocol contract body] (.split prompt "\n" 2)
        decoder (json.JSONDecoder))
  (+ (len (.encode (+ protocol "\n" contract "\n") "utf-8"))
     (max (gfor field pinned-fields
       (do
         (setv marker (+ (json.dumps field) ":")
               start (+ (.index body marker) (len marker))
               [_ end] (decoder.raw_decode body start))
         (len (.encode (cut body 0 end) "utf-8")))))))

(defclass FixturePreflight [unittest.TestCase]
  (defn test-recorded-edit-round-trips [self]
    (record-pair self)))

(defclass ProjectCanonicalPrefixTest [unittest.TestCase]
  (defn test-reordered-pins-are-in-shared-byte-prefix [self]
    (setv prompts (record-pair self)
          shared (len (os.path.commonprefix (lfor prompt prompts (.encode prompt "utf-8"))))
          required (max (map pinned-end prompts))
          metric f"Shared UTF-8 prefix: {shared} bytes; complete pinned fields end by byte {required}.")
    (self.assertGreaterEqual shared required metric)
    (print metric)))
