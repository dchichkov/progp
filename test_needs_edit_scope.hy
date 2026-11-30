(import hy subprocess unittest project_agent project_forms)
(import pathlib [Path])
(import tempfile [TemporaryDirectory])
(import unittest.mock [patch])
(import project_fixture [check-fixture replay])

(setv claim "Change the generated subject's answer."
      subject "fixture_scope_subject.hy"
      required ["project_agent.hy" "project_forms.hy"]
      witness "(import unittest fixture_scope_subject)\n(defclass Answer [unittest.TestCase]\n  (defn test_answer [self]\n    (.assertEqual self (fixture_scope_subject.answer) 2)))\n")

(defn seed [case folder]
  (setv root (/ folder "seed"))
  (.mkdir root)
  (defn git [#* args]
    (setv result (subprocess.run ["git" "-C" (str root) "-c" "commit.gpgsign=false" #* args]
                                 :capture_output True :text True))
    (.assertEqual case result.returncode 0 result.stderr)
    (.strip result.stdout))
  (git "init" "--quiet")
  (git "config" "user.name" "Scope Fixture")
  (git "config" "user.email" "scope@example.test")
  (.write-text (/ root "README.md") "Generated scope replay.\n")
  (.write-text (/ root subject) "(defn answer [] 1)\n")
  (for [path required]
    (.write-text (/ root path) ";; Tracked scope fixture entry.\n"))
  (.write-text (/ root "test_scope_baseline.hy")
    "(import unittest fixture_scope_subject)\n(defclass Seed [unittest.TestCase]\n  (defn test_answer [self]\n    (.assertEqual self (fixture_scope_subject.answer) 1)))\n")
  (git "add" ".")
  (git "commit" "--quiet" "-m" "Pin the generated replay")
  [root (git "rev-parse" "HEAD") git])

(defn trial [case folder root base label selected declaration-stage]
  (setv ordinary (hy.as-model `(milestone ~claim [~@selected] "Keep the selection explicit."))
        declared (hy.as-model `(milestone ~claim [~@selected] "Keep the selection explicit." (needs-edit ~@required)))
        calls [] edit-scopes []
        edit-name (hy.mangle "verified-patch!")
        real-edit (getattr project_agent edit-name)
        respond (replay ordinary (hy.as-model `(acceptance "test_scope_witness.hy" ~witness))
                        '(edits) '(review "The fixture was not changed." 7)))
  (defn select-at-pin [run intent tracked]
    ;; Supply the draft as input, without spending a provider call choosing it.
    (project_forms.milestone (if (= declaration-stage "test") declared ordinary) tracked))
  (defn request-edit [run context name modules]
    (setv incoming context)
    (when (= declaration-stage "edit")
      ;; Add the declaration after the real red gate so the edit guard is tested independently.
      (setv plan (project_forms.milestone declared (sorted (get run :snapshot :entries)))
            incoming (| context {"milestone" plan})))
    (try
      (real-edit run incoming name modules)
      (finally
        (.append edit-scopes [(list (get incoming "milestone" "files"))
                              (sorted (get incoming "sources"))]))))
  (defn invoke [policy prompt]
    (setv contract (get (.splitlines prompt) 1))
    (.append calls (cond (.startswith contract "Return (acceptance") "test"
                         (.startswith contract "Return (edits") "edit"
                         True "other"))
    (respond policy prompt))
  (with [_ (patch "project_agent.check_project" :side-effect check-fixture)
         _ (patch "project_agent.choose_milestone" :side-effect select-at-pin)
         _ (patch.object project_agent edit-name :side-effect request-edit)]
    (setv report (project_agent.experiment root base ["README.md"] claim invoke (/ folder label)
                                           :branch (+ "scope-" label))))
  [report calls edit-scopes])

(defn assert-omissions [case report base]
  (.assertEqual case (.get report "base") base (str report))
  (.assertEqual case (.get (.get report "milestone" {}) "files") [subject] (str report))
  ;; The declaration in the milestone is not itself a diagnostic.
  (setv diagnostics (str (dfor [key value] (.items report) :if (!= key "milestone") key value)))
  (.assertIn case "missing" (.lower diagnostics) diagnostics)
  (for [path required]
    (.assertIn case path diagnostics)))

(defclass FixturePreflight [unittest.TestCase]
  (defn test_ordinary_draft_reaches_both_requests [self]
    (with [tmp (TemporaryDirectory)]
      (setv folder (Path tmp)
            [root base git] (seed self folder)
            [report calls scopes] (trial self folder root base "control" [subject] None))
      (.assertEqual self (.get report "base") base (str report))
      (.assertEqual self (.get (.get report "milestone" {}) "files") [subject] (str report))
      (.assertEqual self (cut calls 0 1) ["test"] (str report))
      (.assertIn self "edit" calls (str report))
      (.assertEqual self scopes [[[subject] [subject]]]))))

(defclass NeedsEditScope [unittest.TestCase]
  (defn test_both_requests_enforce_the_same_pinned_scope [self]
    (with [tmp (TemporaryDirectory)]
      (setv folder (Path tmp)
            [root base git] (seed self folder)
            [report calls scopes] (trial self folder root base "planner-omitted" [subject] "test"))
      (.assertEqual self calls [] (str report))
      (assert-omissions self report base)

      (setv [report calls scopes] (trial self folder root base "edit-omitted" [subject] "edit"))
      (.assertEqual self calls ["test"] (str report))
      (assert-omissions self report base)
      (.assertEqual self scopes [[[subject] [subject]]])

      (setv selected (+ [subject] required)
            [report calls scopes] (trial self folder root base "explicitly-selected" selected "test"))
      (.assertEqual self (.get report "base") base (str report))
      (.assertEqual self (set (.get (.get report "milestone" {}) "files" [])) (set selected) (str report))
      (.assertEqual self (cut calls 0 1) ["test"] (str report))
      (.assertEqual self (git "rev-parse" "HEAD") base)
      (.assertEqual self (git "status" "--porcelain") ""))))
