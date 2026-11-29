(import json tempfile unittest)
(import pathlib [Path])
(import project_agent [choose-milestone])
(import repo_files [snapshot])
(import test_milestone_correction [good make-fixture milestone-for])
(import agent_forms [source-of])

(defclass PlannerSourceDiscovery [unittest.TestCase]
  (defn test_the_planner_discovers_only_the_source_actions_it_can_take_now [self]
    (with [tmp (tempfile.TemporaryDirectory)]
      (setv [root base] (make-fixture tmp) pin (snapshot root base) prompts []
            select (+ "(inspect [" (json.dumps good) "])")
            read (+ "(context-read \"sources\" " (json.dumps good) " 1 1)")
            milestone (source-of (milestone-for good)))
      ;; The real source reader and subsequent excerpt must both use the original commit.
      (.write-text (/ root good) "UNCOMMITTED = True\n")
      (defn provider [_ prompt]
        (setv [protocol contract source] (.split prompt "\n" 2) payload (json.loads source))
        (.append prompts [(+ protocol "\n" contract) payload])
        {"source" (get [select read milestone] (- (len prompts) 1)) "fixture" True})
      (setv chosen (choose-milestone {:invoke provider :snapshot pin :confirm-tokens 100000
                                      :report {"requests" [] "base" base}}
                                     {} (list (get pin :entries))))
      (.assertEqual self (get chosen "files") [good])
      (.assertEqual self (len prompts) 3)
      (setv [[initial opening] [selected context] [after last]] prompts)
      (.assertNotIn self "sources" opening)
      (.assertIn self "(inspect [" initial)
      (.assertNotIn self "(context-read \"sources\"" initial "Opening planner advertised unavailable source excerpts.")
      (.assertIn self "(context-read \"sources\"" selected)
      (.assertNotIn self "(inspect [" selected "A second source selection is unavailable.")
      (.assertIn self "(milestone " after)
      (.assertEqual self (get last "requested_excerpt" "text") "VALUE = 'draft'")
      (.assertNotIn self "UNCOMMITTED" (get last "requested_excerpt" "text")))))
