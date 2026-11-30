(import inspect json re unittest project_agent)
(import pathlib [Path])
(import tempfile [TemporaryDirectory])
(import unittest.mock [patch])
(import project_fixture [check-fixture replay])

(setv git project_agent.git
      developer "repair-developer@fixture.test"
      left "(defn value [] 1)\n(defn label [] \"left-label\")\n"
      right "(defn value [] 2)\n(defn label [] \"right-label\")\n"
      witness-path "test_repair_from_witness.hy"
      witness "(import unittest repair_left repair_right)\n(defclass Witness [unittest.TestCase]\n  (defn test_values [self]\n    (.assertEqual self [(repair_left.value) (repair_right.value)] [11 22])))\n"
      regression "(import unittest repair_left repair_right)\n(defclass Existing [unittest.TestCase]\n  (defn test_labels [self]\n    (.assertEqual self [(repair_left.label) (repair_right.label)] [\"left-label\" \"right-label\"])))\n"
      ordinary "(edits (replace \"repair_left.hy\" \"[] 1)\" \"[] 11)\") (replace \"repair_right.hy\" \"[] 2)\" \"[] 22)\"))"
      old-edit "(edits\n  (replace \"repair_left.hy\" \"[] 1)\" \"[] 11)\")\n  (replace \"repair_left.hy\" \"left-label\" \"failed-old-left\")\n  (replace \"repair_right.hy\" \"[] 2)\" \"[] 22)\"))"
      old-amend "(amend\n  (replace \"repair_right.hy\" \"right-label\" \"failed-old-right\"))"
      fix-plain "(amend (replace \"repair_left.hy\" \"failed-old-left\" \"left-label\"))"
      fix-amended "(amend (replace \"repair_left.hy\" \"failed-old-left\" \"left-label\") (replace \"repair_right.hy\" \"failed-old-right\" \"right-label\"))"
      offer-pattern (re.compile r"\(repair-from\s+\x22([0-9a-f]{64})\x22\)"))

(defn provision [folder]
  (setv root (/ folder "project"))
  (.mkdir root)
  (git root "init" "-q")
  (for [[name body] [["repair_left.hy" left] ["repair_right.hy" right]
                     ["test_repair_existing.hy" regression]
                     ["GUIDELINES.md" "Judge whether the patch preserves the existing caller.\n"]]]
    (.write-text (/ root name) body :encoding "utf-8"))
  (git root "add" ".")
  (commit-fixture root "Pin recovery fixture")
  [root (git root "rev-parse" "HEAD")])

(defn commit-fixture [root message]
  (git root "-c" "user.name=Fixture" "-c" "user.email=fixture@example.test"
       "commit" "--allow-empty" "-qm" message))

(defn run-case [self root base out reply [actor developer] [branch None] [grants None]]
  (setv prompts [] turns [] reviews [] failure None
        fallback (replay
          '(milestone "Change the fixture values without breaking the existing caller." ["repair_left.hy" "repair_right.hy"] "Check another caller.")
          `(acceptance ~witness-path ~witness)
          '(edits)
          '(review "The new values leave both existing labels intact." 8)))
  (.assertFalse self (.exists out) "Every experiment needs a new output directory.")
  (with [_ (patch.dict "os.environ" {"XDG_STATE_HOME" (str (/ out.parent "state"))})
         checker (patch "project_agent.check_project" :side-effect check-fixture)]
    (defn invoke [policy prompt]
      (.append prompts prompt)
      (setv contract (get (.splitlines prompt) 1))
      (when (in "(review " contract) (.append reviews checker.call_count))
      (if (or (and (in "(edits" contract) (in "(replace" contract))
              (in "(repair-from" contract))
          (do
            (setv n (len turns))
            (.append turns [prompt contract checker.call_count])
            {"fixture" True "source" (reply n prompt contract)})
          (fallback policy prompt)))
    (try
      (project_agent.experiment root base ["GUIDELINES.md"] "Repair fixture values." invoke out
        :actor actor :branch branch #** (if (is grants None) {} {"attempt_grants" grants}))
      (except [error ValueError] (setv failure (str error)))))
  (setv record (/ out "report.json"))
  (.assertTrue self (.is-file record) "The experiment must leave a report.")
  (setv report (json.loads (.read-text record :encoding "utf-8")))
  (when (= (get report "status") "failed")
    (setv failure (get report "error")))
  {"report" report "record" record
   "failure" failure "prompts" prompts "turns" turns "reviews" reviews "calls" checker.call_count})

(defn completed-failure [self folder root base]
  (defn historical-reply [n prompt contract]
    (when (= n 1) (.assertIn self "(amend" contract))
    (get [old-edit old-amend] n))
  (setv result (run-case self root base (/ folder "historical") historical-reply)
        report (get result "report") attempts (get report "attempts") turns (get result "turns"))
  (.assertIsNotNone self (get result "failure"))
  (.assertNotEqual self (get report "status") "passed")
  (.assertIs self (get report "baseline" "passed") True)
  (.assertIs self (get report "red" "failed") True)
  (.assertEqual self (len attempts) 2)
  (.assertEqual self (len turns) 2)
  (.assertEqual self (get result "reviews") [])
  (for [attempt attempts]
    (.assertIs self (get attempt "acceptance" "passed") True))
  ;; Both candidates reached real acceptance and regression, and neither got a review.
  (.assertEqual self (- (get turns 1 2) (get turns 0 2)) 2)
  (.assertEqual self (- (get result "calls") (get turns 1 2)) 2)
  (.assertFalse self (.exists (/ folder "historical" "change.patch")))
  result)

(defn verified [self result root base branch]
  (setv report (get result "report") turns (get result "turns"))
  (.assertIsNone self (get result "failure"))
  (.assertEqual self (get report "status") "passed")
  (.assertIs self (get report "red" "failed") True)
  (.assertTrue self (any (gfor a (get report "attempts") (.get (.get a "acceptance" {}) "passed"))))
  (.assertEqual self (get result "reviews") [(+ (get (get turns -1) 2) 2)]
    "Review must follow the new run's acceptance and regression checks.")
  (.assertEqual self (set (get (if (in "changed_paths" report) report (get report "patch")) "changed_paths"))
    #{"repair_left.hy" "repair_right.hy" "test_repair_from_witness.hy"})
  (.assertEqual self (git root "rev-parse" "HEAD") base)
  (.assertEqual self (git root "rev-parse" f"{branch}^") base)
  (.assertEqual self (.strip (git root "show" f"{branch}:repair_left.hy")) (.strip (.replace left "[] 1)" "[] 11)")))
  (.assertEqual self (.strip (git root "show" f"{branch}:repair_right.hy")) (.strip (.replace right "[] 2)" "[] 22)")))
  (.assertEqual self (.strip (git root "show" f"{branch}:{witness-path}")) (.strip witness)))

(defn normal-publication [self folder root base]
  (setv result (run-case self root base (/ folder "ordinary") (fn [n prompt contract] ordinary) :branch "ordinary-verified"))
  (.assertEqual self (len (get result "turns")) 1)
  (.assertIsNone self (.search offer-pattern (get result "turns" 0 0)))
  (verified self result root base "ordinary-verified")
  result)

(defclass FixturePreflight [unittest.TestCase]
  (defn test_generated_project_exercises_the_ordinary_contract [self]
    (with [temp (TemporaryDirectory)]
      (setv folder (Path temp) [root base] (provision folder))
      (completed-failure self folder root base)
      (normal-publication self folder root base))))

(defn grant [root result index]
  ;; The trusted host selects a repository and a zero-based attempt in an on-disk report.
  ;; The ordinary historical run was not given any recovery metadata or grant.
  {"repository" (str (.resolve root)) "report" (str (get result "record")) "attempt" index})

(defn offered [self prompt contract]
  (.assertIn self "(repair-from" contract)
  (setv match (.search offer-pattern prompt))
  (.assertIsNotNone self match "The edit request must show a usable Lisp invocation with the granted content address.")
  (.group match 1))

(defn protected [self result]
  (for [prompt (get result "prompts")]
    (.assertNotIn self "failed-old-left" prompt)
    (.assertNotIn self "failed-old-right" prompt)))

(defclass RepairFromAttempt [unittest.TestCase]
  (defn test_host_granted_repair_is_a_draft_not_a_verified_patch [self]
    (.assertIn self "attempt_grants" (. (inspect.signature project_agent.experiment) parameters)
      "The ordinary experiment entry point must accept a trusted host's failed-attempt grant.")
    (with [temp (TemporaryDirectory)]
      (setv folder (Path temp) [root base] (provision folder)
            history (completed-failure self folder root base)
            clean (normal-publication self folder root base)
            ids []
            expected-left (.replace (.replace left "[] 1)" "[] 11)") "left-label" "failed-old-left")
            expected-right (.replace right "[] 2)" "[] 22)"))
      (for [[index original fix draft-right] [[0 old-edit fix-plain expected-right]
                                             [1 old-amend fix-amended (.replace expected-right "right-label" "failed-old-right")]]]
        (defn recover [n prompt contract]
          (if (= n 0)
              (do
                (setv address (offered self prompt contract))
                (.assertNotIn self "failed-old-left" prompt "An offer must not eagerly disclose the draft.")
                (.append ids address)
                f"(repair-from \"{address}\")")
              (do
                (.assertIn self "(amend" contract)
                ;; Match complete Lisp/JSON string literals, including whitespace and final newlines.
                (for [exact [original expected-left draft-right]]
                  (.assertIn self (json.dumps exact) prompt "Recovery must expose the exact tested source and effective draft."))
                (for [provenance [(get ids -1) base developer]]
                  (.assertIn self provenance prompt "The recovered draft must identify its provenance."))
                fix)))
        (setv branch f"repaired-{index}"
              result (run-case self root base (/ folder branch) recover :branch branch :grants [(grant root history index)]))
        (.assertEqual self (len (get result "turns")) 2)
        (.assertEqual self (get result "turns" 0 2) (get result "turns" 1 2)
          "Importing evidence must not itself run candidate CI.")
        (verified self result root base branch))
      (.assertNotEqual self (get ids 0) (get ids 1))
      (setv address (get ids 0) plain-grant (grant root history 0)
            command f"(repair-from \"{address}\")"
            reshaped (.replace old-edit "\n" " ")
            unchanged (run-case self root base (/ folder "unchanged")
              (fn [n prompt contract] (if (= n 0) command reshaped))
              :branch "never-unchanged" :grants [plain-grant]))
      (.assertGreaterEqual self (len (get unchanged "turns")) 2)
      (.assertEqual self (get unchanged "calls") (get unchanged "turns" 0 2)
        "A different Lisp spelling of the same recovered files must not reach candidate CI.")
      (.assertNotEqual self (get unchanged "report" "status") "passed")
      (.assertEqual self (get unchanged "reviews") [])
      (.assertEqual self (.strip (git root "branch" "--list" "never-unchanged")) "")

      (setv clone (/ folder "other-project"))
      (git root "clone" "--quiet" "." (str clone))
      (.assertEqual self (git clone "rev-parse" "HEAD") base)
      (commit-fixture root "Change the pin without changing the fixture files")
      (setv other-base (git root "rev-parse" "HEAD")
            unknown (if (= address (* "0" 64)) (* "1" 64) (* "0" 64)))
      (for [[name repo pin actor grants requested visible] [
              ["no-grant" root base developer None address False]
              ["ungranted-digest" root base developer [plain-grant] unknown True]
              ["wrong-actor" root base "different-developer@fixture.test" [plain-grant] address False]
              ["wrong-repo" clone base developer [plain-grant] address False]
              ["wrong-pin" root other-base developer [plain-grant] address False]
              ["passing-record" root base developer [(grant root clean 0)] address False]]]
        (with [_ (.subTest self :denial name)]
          (setv out (/ folder name)
                denial (run-case self repo pin out (fn [n prompt contract] f"(repair-from \"{requested}\")")
                  :actor actor :branch "never-denied" :grants grants))
          (protected self denial)
          (.assertNotEqual self (get denial "report" "status") "passed")
          (.assertFalse self (.exists (/ out "change.patch")))
          (.assertEqual self (get denial "reviews") [])
          (.assertEqual self (.strip (git repo "branch" "--list" "never-denied")) "")
          (when (get denial "turns")
            (.assertEqual self (get denial "calls") (get denial "turns" 0 2)))
          (when (not visible)
            (for [[prompt contract calls] (get denial "turns")]
              (.assertIsNone self (.search offer-pattern prompt) "An invalid grant must not produce an offer."))))))))
