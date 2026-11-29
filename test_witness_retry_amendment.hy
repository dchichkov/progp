(import hy subprocess unittest project_agent)
(import pathlib [Path])
(import tempfile [TemporaryDirectory])
(import unittest.mock [patch])
(import project_fixture [check-fixture replay])
(import test_witness_preflight [candidate checked? claim diagnostic original public-test reader selectors])

(setv filename "test_retry_fixture.hy"
      module "test_retry_fixture"
      missing-name "test_missing_fixture.hy"
      broken (candidate "HEAD~1" True)
      corrected (candidate "HEAD" True)
      product (+ original reader)
      full `(acceptance ~filename ~corrected)
      amendment `(amend (replace ~filename "HEAD~1" "HEAD"))
      review '(review "The reader opens the tracked guidelines and preserves the default document." 8))

(defn strings-in [value]
  (cond
    (isinstance value str) [value]
    (isinstance value dict) (strings-in (list (.values value)))
    (or (isinstance value list) (isinstance value tuple))
    (lfor part value item (strings-in part) item)
    True []))

(defn serialized [reply operator]
  (next (gfor item (strings-in reply)
              :if (.startswith (.lstrip item) (+ "(" operator)) item) ""))

(defn trial [case mode]
  (with [folder (TemporaryDirectory)]
    (setv root (/ (Path folder) "seed") out (/ (Path folder) "run")
          checkout (/ out "checkout") branch "review-retry"
          guidelines "# Generated guidelines\nKeep the default document stable.\n"
          prompts [] replies [] witness-marks [] edit-marks [] trees [] canonical []
          refusals {"first" amendment
                    "stale" `(amend (replace ~filename "HEAD~2" "HEAD"))
                    "missing" `(amend (replace ~missing-name "HEAD~1" "HEAD"))
                    "product" `(amend (replace "fixture_subject.hy" ~original ~product))
                    "other-test" `(amend (replace "test_public_fixture.hy" ~public-test ""))}
          plan `(milestone ~claim ["fixture_subject.hy"] "Keep the reader pinned to the tracked document.")
          edit (if (= mode "frozen")
                 `(edits (replace "fixture_subject.hy" ~original ~product)
                         (replace ~filename ~corrected ~broken))
                 `(edits (replace "fixture_subject.hy" ~original ~product))))
    (.mkdir root)
    (defn git [#* argv]
      (setv result (subprocess.run ["git" "-C" (str root) "-c" "commit.gpgsign=false" #* argv]
                                   :capture_output True :text True))
      (.assertEqual case result.returncode 0 result.stderr)
      result.stdout)
    (defn contents [name]
      (setv path (/ checkout name))
      (when (.is-file path) (.read-text path :encoding "utf-8")))
    (defn snapshot []
      (when (.is-dir checkout)
        (.append trees [(contents "fixture_subject.hy") (contents "test_public_fixture.hy")
                        (contents missing-name) (contents filename)])))
    (git "init" "--quiet")
    (git "config" "user.name" "Fixture Author")
    (git "config" "user.email" "fixture@example.test")
    (.write-text (/ root "README.md") "Read the tracked guidelines.\n" :encoding "utf-8")
    (.write-text (/ root "fixture_subject.hy") original :encoding "utf-8")
    (.write-text (/ root "test_public_fixture.hy") public-test :encoding "utf-8")
    (git "add" ".")
    (git "commit" "--quiet" "-m" "Seed without guidelines")
    (.write-text (/ root "GUIDELINES.md") guidelines :encoding "utf-8")
    (git "add" "GUIDELINES.md")
    (git "commit" "--quiet" "-m" "Track the guidelines")
    (setv base (.strip (git "rev-parse" "HEAD")))
    (.assertEqual case (git "show" "HEAD:GUIDELINES.md") guidelines)
    (.assertNotIn case "GUIDELINES.md" (git "ls-tree" "--name-only" "HEAD~1"))
    (.assertEqual case (.replace broken "HEAD~1" "HEAD") corrected)
    (defn recorded [proposal stage request]
      ;; Use the fixture provider's response envelope for every reply. Its
      ;; canonical witness request identifies the same stage on retries.
      (setv provider (replay plan proposal edit review))
      (for [earlier (cut canonical 0 stage)]
        (provider #* earlier))
      (provider #* request))
    (with [checker (patch "project_agent.check_project" :side-effect check-fixture)]
      (defn invoke [policy prompt]
        (setv request [policy prompt] contract (get (.splitlines prompt) 1))
        (cond
          (not canonical)
          (do (.append canonical request) (recorded full 0 request))

          (.startswith contract "Return (edits")
          (do
            (snapshot)
            (.append edit-marks [(selectors checker) (contents filename)])
            (when (= (len canonical) 2) (.append canonical request))
            (recorded full 2 request))

          (= (len canonical) 3)
          (recorded full 3 request)

          True
          (do
            (snapshot)
            (setv attempt (len prompts)
                  proposal (cond
                    (= mode "first") amendment
                    (= attempt 0) `(acceptance ~filename ~broken)
                    (in mode refusals) (get refusals mode)
                    (and (= attempt 1) (in mode ["amend" "frozen"])) amendment
                    True full))
            (when (= (len canonical) 1) (.append canonical request))
            (.append prompts prompt)
            (.append witness-marks [(selectors checker) checker.call_count])
            (setv reply (recorded proposal 1 (get canonical 1)))
            (.append replies reply)
            reply)))
      (setv report (project_agent.experiment root base ["README.md" "GUIDELINES.md"] claim invoke out
                                             :branch branch :keep-checkout True)
            calls (selectors checker)
            count checker.call_count))
    (snapshot)
    (setv published (.strip (git "branch" "--list" branch)))
    {"report" report "prompts" prompts "replies" replies "witness-marks" witness-marks
     "edit-marks" edit-marks "calls" calls "ci-count" count "trees" trees
     "retained" (contents filename) "published" published
     "published-source" (when published (git "show" (+ branch ":fixture_subject.hy")))}))

(defn assert-red-before-edit [case run]
  (setv prompts (get run "prompts") detail (str (get run "report")))
  (.assertEqual case (len prompts) 2 detail)
  (.assertIn case diagnostic (get prompts 1))
  (setv [[_ initial-count] [retry-calls retry-count]] (get run "witness-marks"))
  (.assertEqual case retry-count (+ initial-count 1)
                "The rejected setup must spend CI only on isolated fixture preflight.")
  (.assertTrue case (checked? retry-calls module True))
  (.assertFalse case (checked? retry-calls module))
  (.assertTrue case (get run "edit-marks") detail)
  (setv [before-edit witness] (get run "edit-marks" 0))
  (.assertTrue case (checked? (cut before-edit (len retry-calls) None) module True))
  (.assertTrue case (checked? before-edit module)
               "The corrected witness must run on the unmodified project before edit.")
  (.assertEqual case witness corrected)
  before-edit)

(defn assert-published [case run before-edit]
  (setv report (get run "report"))
  (.assertTrue case (checked? (cut (get run "calls") (len before-edit) None) module))
  (.assertEqual case (get report "status") "passed" (str report))
  (.assertTrue case (get run "published"))
  (.assertEqual case (get run "published-source") product)
  (.assertEqual case (get run "retained") corrected))

(defclass FixturePreflight [unittest.TestCase]
  (defn test_generated_project_supports_full_witness_replacement [self]
    (setv run (trial self "full"))
    (assert-published self run (assert-red-before-edit self run))))

(defclass WitnessRetryAmendment [unittest.TestCase]
  (defn test_ordinary_retry_advertises_and_accepts_the_exact_amendment [self]
    (setv run (trial self "amend") prompts (get run "prompts"))
    (.assertGreaterEqual self (len prompts) 2 (str (get run "report")))
    (.assertNotRegex self (get prompts 0) r"\(amend\s+\(replace\b")
    (.assertRegex self (get prompts 1) r"\(amend\s+\(replace\b"
                  "After fixture preflight fails, the ordinary retry must show the guarded native amendment.")
    (assert-published self run (assert-red-before-edit self run))
    (setv replacement (trial self "full"))
    (assert-published self replacement (assert-red-before-edit self replacement))
    (setv short (serialized (get run "replies" 1) "amend")
          complete (serialized (get replacement "replies" 1) "acceptance"))
    (.assertTrue self short "Record the serialized amendment actually returned by the provider.")
    (.assertTrue self complete "Record the serialized full replacement for the same corrected witness.")
    (.assertLess self (len (.encode short "utf-8")) (len (.encode complete "utf-8"))))

  (defn test_refused_amendments_do_not_spend_witness_ci_or_change_other_files [self]
    (for [mode ["first" "stale" "missing" "product" "other-test"]]
      (with [(self.subTest :target mode)]
        (setv run (trial self mode) marks (get run "witness-marks"))
        (.assertGreaterEqual self (len marks) (if (= mode "first") 1 2) (str (get run "report")))
        (.assertFalse self (get run "edit-marks"))
        (.assertFalse self (get run "published"))
        (.assertEqual self (- (get run "ci-count") (get marks 0 1))
                      (if (= mode "first") 0 1)
                      "Only the deliberately broken full proposal may reach fixture CI.")
        (.assertTrue self (get run "trees"))
        (for [[subject public missing witness] (get run "trees")]
          (.assertEqual self [subject public missing] [original public-test None])
          (.assertIn self witness (if (= mode "first") [None] [None broken]))))))

  (defn test_product_edit_cannot_rewrite_the_verified_witness [self]
    (setv run (trial self "frozen"))
    (assert-red-before-edit self run)
    (.assertFalse self (get run "published") "The product edit includes an unauthorized write to the verified witness.")
    (for [[subject public missing witness] (get run "trees")]
      (.assertEqual self [subject public missing] [original public-test None])
      (.assertIn self witness [None broken corrected]))))
