(import subprocess unittest re)
(import pathlib [Path])
(import tempfile [TemporaryDirectory])
(import unittest.mock [patch])
(import agent_forms [source-of])
(import project_fixture [check-fixture replay])
(import test_acceptance_source_anchor [acceptance field read-source regression])
(import test_context_batch_history [delivered-excerpts prompt-body])
(import project_agent)

(setv pinned {"answer.hy" "(defn answer [] 0)\n(defn unchanged [] 7)\n(defn decorate [f] f)\n(defn [decorate] decorated []\n  :decorated-body-921)\n"
              "bindings.hy" "(setv initial-binding :binding-peer-642\n      later-binding :later-body-314)\n"}
      private-marker "generated-unselected-body-853"
      prior ["answer.hy" 2 1]
      useful [["answer.hy" 3 1] ["bindings.hy" 2 1]]
      decorated ["answer.hy" "(defn decorated [" 4]
      binding ["bindings.hy" "(setv later-binding" 2]
      binding-peer ["bindings.hy" 1 1]
      decorated-peer ["answer.hy" 5 1]
      page-form (re.compile r"\(context-read\s+\x22sources\x22\s+\x22([^\x22]+)\x22\s+([1-9][0-9]*)\s+([1-9][0-9]*)\s*\)"))

;; Exercise a source page that the original prompt does not already include.
;; Keep the numbered lookup lines fixed and give each file a signature index.
(for [member (list pinned)]
  (+= (get pinned member) (+ "(defn fixture-padding [] None)\n" (* "; padding\n" 520))))

(defn read-form [pin]
  (source-of (read-source #* pin)))

(defn batch [forms]
  (+ "(inspect " (.join " " forms) ")"))

(defn expected [pin]
  (setv [member start count] pin
        lines (.splitlines (get pinned member))
        offset (- start 1))
  {"field" "sources" "member" member "start" start "total_lines" (len lines)
   "text" (.join "\n" (cut lines offset (+ offset (min count 80))))})

(defn records [prompt]
  (setv unique [])
  (for [record (delivered-excerpts (prompt-body prompt))]
    (when (not (in record unique)) (.append unique record)))
  unique)

(defn suggestions [prompt]
  (setv found [])
  (for [[key value] (.items (prompt-body prompt))]
    (when (and (isinstance value str)
               (any (gfor part ["error" "retry" "correction" "suggest"] (in part key))))
      (.extend found (.finditer page-form value))))
  found)

(defn run-case [respond]
  (with [folder (TemporaryDirectory)]
    (setv root (Path folder) repo (/ root "repo") out (/ root "run")
          prompts [] problem None selected (list pinned))
    (.mkdir repo)
    (defn git [#* args]
      (.strip (subprocess.check-output ["git" "-C" (str repo) #* args] :text True :stderr subprocess.STDOUT)))
    (git "init" "--quiet")
    (.write-text (/ repo "README.md") "Generated source lookup fixture.\n")
    (.write-text (/ repo "GUIDELINES.md") "Judge whether the answer changes without disturbing the existing check.\n")
    (for [[member text] (.items pinned)] (.write-text (/ repo member) text))
    (.write-text (/ repo "not_selected.hy") (+ "(defn unselected [] :" private-marker ")\n"))
    (.write-text (/ repo "test_probe_regression.hy") regression)
    (git "add" "--" ".")
    (git "-c" "user.name=Fixture" "-c" "user.email=fixture@example.test" "-c" "commit.gpgsign=false" "commit" "--quiet" "-m" "Pin generated lookup fixture")
    (setv ref (git "rev-parse" "HEAD")
          fallback (replay
            `(milestone "Return one from the answer without changing the regression." ~selected "Repeat with another generated fixture.")
            `(acceptance "test_probe_acceptance.hy" ~acceptance)
            '(edits (replace "answer.hy" "(defn answer [] 0)" "(defn answer [] 1)"))
            '(review "Only the answer changes; the existing check still passes." 8)))
    (defn provider [policy prompt]
      (when (in "Return (acceptance" (get (.splitlines prompt) 1))
        (setv index (len prompts))
        (.append prompts prompt)
        (setv reply (respond index prompt))
        (when reply (return {"fixture" True "source" reply})))
      (fallback policy prompt))
    (with [checked (patch "project_agent.check_project" :side-effect check-fixture)]
      (try
        (project_agent.experiment repo ref None "Repair the generated answer using the pinned Hy files." provider out)
        (except [error Exception] (setv problem (str error)))))
    (setv report (/ out "report.json"))
    {"prompts" prompts "problem" problem
     "detail" (or problem (when (.is-file report) (.read-text report)) "No experiment report.")
     "patch" (.is-file (/ out "change.patch")) "journal" (.is-file (/ out "activity.sqlite3"))
     "suites" (lfor call checked.call_args_list
                 (if (> (len call.args) 1) (get call.args 1) (get call.kwargs "modules")))}))

(defn assert-finished [self result]
  (.assertIsNone self (get result "problem"))
  (.assertTrue self (get result "patch") (get result "detail"))
  (.assertTrue self (get result "journal"))
  (for [module ["test_probe_acceptance" "test_probe_regression"]]
    (.assertTrue self (any (gfor suite (get result "suites") (in module suite))) (str (get result "suites")))))

(defn assert-allowance [self prompt count]
  (.assertRegex self (or (field prompt "read_allowance") "") (+ r":excerpts\s+" (str count) r"\b")))

(defn miss-batch [miss peer position]
  (batch (lfor pin (if (= position 1) [miss peer] [peer miss]) (read-form pin))))

(defn assert-no-rejected-source [self prompt peers]
  (.assertEqual self (records prompt) [(expected prior)])
  (for [peer peers]
    (.assertNotIn self (get (expected peer) "text") prompt))
  (.assertNotIn self private-marker prompt))

(defclass FixturePreflight [unittest.TestCase]
  (defn test_numeric_batch_in_the_same_pinned_experiment [self]
    (setv numeric (+ [["answer.hy" 1 80]] useful))
    (defn respond [index _]
      (cond (= index 0) (read-form prior)
            (= index 1) (batch (lfor pin numeric (read-form pin)))))
    (setv result (run-case respond) prompts (get result "prompts"))
    (assert-finished self result)
    (.assertEqual self (len prompts) 3)
    (for [peer [binding-peer decorated-peer]]
      (.assertNotIn self (get (expected peer) "text") (get prompts 0)))
    (.assertIn self (expected prior) (records (get prompts 1)))
    (for [pin numeric] (.assertIn self (expected pin) (records (get prompts 2))))))

(defn assert-retry [self miss peer position marker]
  (setv member (get miss 0) retry None)
  (defn respond [index prompt]
    (nonlocal retry)
    (cond (= index 0) (read-form prior)
          (= index 1) (miss-batch miss peer position)
          (= index 2)
            (do (setv retry (next (gfor match (suggestions prompt)
                                    :if (and (= (.group match 1) member) (= (.group match 2) "1")) match) None))
                (when retry
                  (batch (+ [(.group retry 0)] (lfor pin useful (read-form pin))))))))
  (setv result (run-case respond) prompts (get result "prompts"))
  (.assertGreaterEqual self (len prompts) 3 (get result "detail"))
  (setv correction (get prompts 2) diagnostic (or (field correction "context_read_error") ""))
  (.assertIn self member diagnostic "A literal miss should identify the authorized member, not just say that no line matched.")
  (.assertRegex self (.sub page-form "" diagnostic)
    (+ r"(?i)\b(?:request|read|item|entry|element|lookup|position|index|excerpt)\b[^0-9\n]{0,24}" (str position) r"\b"))
  (.assertIsNotNone self retry "The correction must offer a numeric first-page read for the failed member.")
  (for [offer (suggestions correction)] (.assertIn self (.group offer 1) pinned))
  (assert-no-rejected-source self correction [peer])
  (assert-allowance self correction 3)
  (.assertEqual self (len prompts) 4 (get result "detail"))
  (setv resumed (get prompts 3) target (expected [member 1 (int (.group retry 3))]))
  (.assertIn self marker (get target "text"))
  (for [excerpt (+ [(expected prior) target] (lfor pin useful (expected pin)))]
    (.assertIn self excerpt (records resumed)))
  (assert-allowance self resumed 0)
  (assert-finished self result))

(defclass AcceptanceContextRecovery [unittest.TestCase]
  (defn test_decorated_definition_miss_at_second_request [self]
    (assert-retry self decorated binding-peer 2 "(defn [decorate] decorated []"))

  (defn test_later_setv_binding_miss_at_first_request [self]
    (assert-retry self binding decorated-peer 1 "later-binding :later-body-314"))

  (defn test_second_miss_allows_one_final_acceptance_without_excerpt_reads [self]
    (defn respond [index _]
      (cond (= index 0) (read-form prior)
            (= index 1) (miss-batch binding decorated-peer 1)
            (= index 2) (miss-batch decorated binding-peer 2)))
    (setv result (run-case respond) prompts (get result "prompts"))
    (.assertEqual self (len prompts) 4 (+ "After a second literal miss, ask once for the ordinary acceptance instead of aborting: " (get result "detail")))
    (setv final-prompt (get prompts 3))
    (assert-allowance self final-prompt 0)
    (assert-no-rejected-source self final-prompt [decorated-peer binding-peer])
    (assert-finished self result)))
