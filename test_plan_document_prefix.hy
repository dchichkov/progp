(import json os.path re unittest)
(import pathlib [Path])
(import project-agent)
(import coder-context [reference])

(defn plan-pair []
  (setv root (. (Path project-agent.__file__) (resolve) parent)
        docs (dfor name ["FEEDBACK.md" "TODO.md" "GUIDELINES.md"]
                   name (.read-text (/ root name) :encoding "utf-8"))
        tracked (+ (list docs) ["project_agent.hy" "coder_context.py"])
        inventories [tracked (+ tracked ["test_project_prefix.hy"])]
        prompts [])
  (defn answer [policy prompt]
    (.append prompts prompt)
    {"source" "(inspect [\"project_agent.hy\"])" "fixture" True})
  (setv run {:invoke answer :report {"requests" []} :confirm-tokens 100000})
  (for [files inventories]
    (project-agent.ask run "plan" "Return one inspected file."
      {"documents" docs "tracked_files" files "goal" "Inspect the project coder."}))
  [docs inventories prompts])

(defn body-text [prompt] (get (.split prompt "\n" 2) 2))

(defclass FixturePreflight [unittest.TestCase]
  (defn test_plan_calls [self]
    (setv [docs inventories prompts] (plan-pair))
    (.assertEqual self (len prompts) 2)
    (for [[prompt files] (zip prompts inventories)]
      (setv body (json.loads (body-text prompt)))
      (.assertEqual self (get body "tracked_files") files)
      (.assertEqual self (set (get body "documents")) (set docs)))))

(defclass PlanDocumentPrefix [unittest.TestCase]
  (defn test_inventory_change_preserves_complete_document_prefix [self]
    (setv [docs inventories prompts] (plan-pair)
          feedback (get docs "FEEDBACK.md")
          expected (.copy docs)
          (get expected "FEEDBACK.md")
          (dict (reference feedback)
                :headings (cut (lfor line (.splitlines feedback)
                                     :if (.startswith line "#") (cut line 0 160)) 0 24)
                :opening (cut feedback 0 900))
          shared (os.path.commonprefix (lfor prompt prompts (.encode prompt "utf-8"))))
    (for [[prompt files] (zip prompts inventories)]
      (setv raw (body-text prompt)
            body (json.loads raw))
      (.assertEqual self (get body "tracked_files") files)
      (.assertEqual self (get body "documents") expected)
      (setv key (re.search "\"documents\"\\s*:\\s*" raw))
      (.assertIsNotNone self key)
      (setv start (.end key)
            [visible size] (.raw_decode (json.JSONDecoder) (cut raw start None))
            end (+ (- (len prompt) (len raw)) start size))
      (.assertEqual self visible expected)
      (.assertEqual self (.count prompt (cut raw start (+ start size))) 1)
      (.assertGreaterEqual self (len shared) (len (.encode (cut prompt 0 end) "utf-8"))
                           "Changing tracked_files interrupted the prefix before the end of documents."))))
