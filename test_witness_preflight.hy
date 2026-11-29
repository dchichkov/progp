(import subprocess unittest project_agent)
(import pathlib [Path])
(import tempfile [TemporaryDirectory])
(import unittest.mock [patch])
(import project_fixture [check-fixture replay])
(import project_witness [prove-witness])

(setv claim "Read the project guidelines without changing the default document."
      original "(defn default-document [] \"GUIDELINES.md\")\n"
      reader "(defn read-guidelines [root] (.read-text (/ root \"GUIDELINES.md\") :encoding \"utf-8\"))\n"
      public-test "(import unittest fixture_subject)\n(defclass PublicContract [unittest.TestCase]\n  (defn test_default_document [self]\n    (.assertEqual self (fixture_subject.default-document) \"GUIDELINES.md\")))\n"
      diagnostic "Fixture revision does not track GUIDELINES.md")

(defn candidate [revision declare]
  (+ "(import subprocess unittest fixture_subject)\n(import pathlib [Path])\n"
     "(defn fixture-document []\n"
     "  (setv result (subprocess.run [\"git\" \"show\" \"" revision ":GUIDELINES.md\"] :capture_output True :text True))\n"
     "  (when (!= result.returncode 0) (raise (RuntimeError \"" diagnostic "\")))\n"
     "  result.stdout)\n"
     "(defclass Behavior [unittest.TestCase]\n"
     "  (defn test_read_guidelines [self]\n"
     "    (.assertTrue self (hasattr fixture_subject \"read_guidelines\"))\n"
     "    (.assertEqual self (fixture_subject.read-guidelines (Path.cwd)) (fixture-document))))\n"
     (if declare
       "(defclass FixturePreflight [unittest.TestCase]\n  (defn test_tracked_document [self]\n    (.assertTrue self (.strip (fixture-document)))))\n"
       "")))

(defn selectors [checker]
  (lfor call checker.call_args_list name (get call.args 1) (str name)))

(defn checked? [names module [preflight False]]
  (any (gfor name names
         (and (.startswith name module)
              (= preflight (in ".FixturePreflight" name))))))

(defclass WitnessPreflight [unittest.TestCase]
  (defn test_project_coder_retries_fixture_before_editing [self]
    (with [tmp (TemporaryDirectory)]
      (setv folder (Path tmp) root (/ folder "seed")
            guidelines (.read-text (.with-name (Path project_agent.__file__) "GUIDELINES.md") :encoding "utf-8")
            broken-name "test_broken_fixture.hy" valid-name "test_valid_fixture.hy"
            good (candidate "HEAD" True))
      (.mkdir root)
      (defn git [#* args]
        (setv result (subprocess.run ["git" "-C" (str root) "-c" "commit.gpgsign=false" #* args]
                                      :capture_output True :text True))
        (.assertEqual self result.returncode 0 result.stderr)
        result.stdout)
      (git "init" "--quiet")
      (git "config" "user.name" "Fixture Author")
      (git "config" "user.email" "fixture@example.test")
      (.write-text (/ root "README.md") "Read the tracked project guidelines.\n")
      (.write-text (/ root "fixture_subject.hy") original)
      (.write-text (/ root "test_public_fixture.hy") public-test)
      (git "add" ".")
      (git "commit" "--quiet" "-m" "Seed the project without guidelines")
      (.write-text (/ root "GUIDELINES.md") guidelines :encoding "utf-8")
      (git "add" "GUIDELINES.md")
      (git "commit" "--quiet" "-m" "Track the guidelines")
      (setv base (.strip (git "rev-parse" "HEAD")))
      (.assertEqual self (git "show" "HEAD:GUIDELINES.md") guidelines)
      (.assertNotIn self "GUIDELINES.md" (git "ls-tree" "--name-only" "HEAD~1"))

      (defn trial [mode]
        (setv out (/ folder mode) branch (+ "review-" mode)
              acceptance-prompts [] edits [] before-edit [] frozen []
              replacement (+ (if (= mode "public-gate")
                              "(defn default-document [] \"README.md\")\n" original)
                             reader)
              plan `(milestone ~claim ["fixture_subject.hy"] "Keep the reader pinned to the project tree.")
              edit `(edits (replace "fixture_subject.hy" ~original ~replacement))
              review '(review "The reader leaves the default document contract intact." 8))
        (with [checker (patch "project_agent.check_project" :side-effect check-fixture)]
          (defn invoke [policy prompt]
            (setv contract (get (.splitlines prompt) 1)
                  use-broken (or (= mode "control")
                                 (and (= mode "preflight") (not acceptance-prompts)))
                  name (if use-broken broken-name valid-name)
                  source (if use-broken (candidate "HEAD~1" (!= mode "control")) good))
            (when (.startswith contract "Return (acceptance")
              (.append acceptance-prompts prompt))
            (when (.startswith contract "Return (edits")
              (when (not edits)
                (.extend before-edit (selectors checker))
                (setv witness (/ out "checkout" (if (= mode "control") broken-name valid-name)))
                (.append frozen (when (.is-file witness) (.read-text witness :encoding "utf-8"))))
              (.append edits prompt))
            ((replay plan `(acceptance ~name ~source) edit review) policy prompt))
          (setv report (project_agent.experiment root base ["README.md" "GUIDELINES.md"] claim invoke out
                                                 :branch branch :keep-checkout True)
                checks (selectors checker)))
        {"report" report "acceptances" acceptance-prompts "edits" edits
         "before-edit" before-edit "checks" checks "frozen" frozen
         "published" (.strip (git "branch" "--list" branch))})

      ;; With no declaration, the red guard hides the missing Git document.
      (setv control (trial "control"))
      (.assertTrue self (get control "edits") (str (get control "report")))
      (.assertTrue self (checked? (get control "before-edit") "test_broken_fixture"))
      (.assertTrue self (checked? (cut (get control "checks") (len (get control "before-edit")) None) "test_broken_fixture"))
      (.assertFalse self (get control "published"))

      (setv result (trial "preflight") report (get result "report") prompts (get result "acceptances"))
      (.assertTrue self (checked? (get result "before-edit") "test_broken_fixture" True)
                   "The checked policy must run the broken fixture's setup case in isolation before any edit.")
      (.assertFalse self (checked? (get result "checks") "test_broken_fixture")
                    "A rejected preflight must not reach the behavioral red check.")
      (.assertEqual self (len prompts) 2 (str report))
      (.assertIn self "FixturePreflight" (get prompts 0))
      (.assertIn self diagnostic (get prompts 1))
      (.assertTrue self (checked? (get result "before-edit") "test_valid_fixture" True))
      (.assertTrue self (checked? (get result "before-edit") "test_valid_fixture"))
      (.assertEqual self (len (get result "edits")) 1 (str report))
      (.assertEqual self (get report "status") "passed" (str report))
      (.assertTrue self (get result "published"))
      (.assertEqual self (get result "frozen") [good])
      (.assertTrue self (checked? (cut (get result "checks") (len (get result "before-edit")) None) "test_valid_fixture"))
      (setv retained (/ folder "preflight" "checkout" valid-name))
      (.assertTrue self (.is-file retained))
      (.assertEqual self (.read-text retained :encoding "utf-8") good)

      ;; The same reader passes the witness but an unrelated public regression blocks publication.
      (setv blocked (trial "public-gate"))
      (.assertTrue self (get blocked "edits") (str (get blocked "report")))
      (.assertTrue self (checked? (cut (get blocked "checks") (len (get blocked "before-edit")) None) "test_public_fixture"))
      (.assertNotEqual self (get blocked "report" "status") "passed")
      (.assertFalse self (get blocked "published")))))

(defclass SetupCoverage [unittest.TestCase]
  (defn test_empty_setup_cannot_prove_a_fixture [self]
    (with [folder (TemporaryDirectory)]
      (setv root (.resolve (Path folder)) calls [] report {}
            behavior "(import unittest)\n(defclass Red [unittest.TestCase] (defn test_gap [self] (.assertEqual self 1 2)))\n"
            proposals (iter [["test_no_setup.hy" (+ behavior "(defclass FixturePreflight [unittest.TestCase])\n")]
                             ["test_plain_red.hy" (+ behavior "(setv label \"FixturePreflight\")\n")]]))
      (defn check [selector]
        (.append calls selector)
        (check-fixture root [selector]))
      (setv [name evidence] (prove-witness {:checkout root :report report} {}
           (fn [feedback] (next proposals)) check))
      (.assertEqual self name "test_plain_red.hy" "An empty setup suite was counted as evidence.")
      (.assertEqual self calls ["test_no_setup.FixturePreflight" "test_plain_red"])
      (.assertFalse self (.exists (/ root "test_no_setup.hy")))
      (.assertTrue self (.is-file (/ root name))))))
