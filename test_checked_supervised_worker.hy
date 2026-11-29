(import json)
(import hy os unittest)
(import pathlib [Path])
(import tempfile [TemporaryDirectory])
(import unittest.mock [patch])
(import agent_forms [source-of])
(import git_publish [git])
(import plan_submission [project-caps])
(import project_agent [experiment])
(import project_fixture [check-fixture replay])

(defclass CheckedSupervisedWorker [unittest.TestCase]
  (defn test_private_resolution_reaches_revision [self]
    (setv sources (.resolve (Path __file__))
          plan (hy.read (.read-text (/ sources.parent "supervised-fix.arti"))))
    (.assertEqual self (str (get plan 2 0)) "defprog"
      "supervised-fix.arti must declare its worker as a checked program")
    (setv caps (project-caps (fn [repo] repo)))
    (for [name ["send!" "mail"]]
      (.assertIn self name caps)
      (.assertTrue self (callable (get caps name))))

    ;; Preserve the legacy lead, but deliver a nonmatching message to the
    ;; same worker before resolving its blocker.
    (setv lead (get plan 1) ticket-block (get lead 4)
          notice "Unrelated notice: tram timetable."
          with-notice `(let ~(get ticket-block 1)
                         (let [worker-address (nth 2 ticket)]
                           (send! worker-address '(notice "Unrelated notice: tram timetable.")))
                         ~@(cut ticket-block 2 None))
          test-lead (hy.models.Expression
                      (+ (list (cut lead 0 4)) [with-notice] (list (cut lead 5 None))))
          submission `(run-plan ~test-lead ~@(cut plan 2 None))
          edit '(edits (replace "value.hy" "(defn ready [] False)" "(defn ready [] True)"))
          fix (replay '(milestone "Make the offline fixture ready." ["value.hy"] "Done.")
                '(acceptance "test_offline_readiness.hy" "(import unittest value) (defclass OfflineReadiness [unittest.TestCase] (defn test_ready [self] (.assertIs self (value.ready) True)))")
                edit '(review "The offline fixture is ready." 8))
          revision-prompts [])
    (defn invoke [policy prompt]
      (setv reply (fix policy prompt))
      (when (or (= (.get reply "source") (source-of edit)) (in "Return (edits" prompt))
        (.append revision-prompts prompt))
      reply)

    (with [scratch (TemporaryDirectory) _ (patch.dict os.environ {"XDG_STATE_HOME" scratch})]
      (setv root (/ (Path scratch) "git") out (/ (Path scratch) "result"))
      (.mkdir root)
      (git root "init" "-q" "-b" "main")
      (git root "config" "user.name" "Test")
      (git root "config" "user.email" "test@progp.test")
      (for [doc ["GUIDELINES.md" "TODO.md"]]
        (.write-text (/ root doc) (.read-text (/ sources.parent doc))))
      (.write-text (/ root "value.hy") "(defn fixture-name [] \"offline\")\n(defn ready [] False)\n")
      (.write-text (/ root "test_base.hy") "(import unittest value) (defclass Base [unittest.TestCase] (defn test_fixture_name [self] (.assertEqual self (value.fixture-name) \"offline\")))")
      (git root "add" ".")
      (git root "commit" "-qm" "Seed offline fixture")
      (setv base (git root "rev-parse" "HEAD"))
      (with [_ (patch "project_agent.check_project" :side-effect check-fixture)]
        (setv result (experiment root "HEAD" None "Make the offline fixture ready." invoke out
                                 :branch "candidate" :submission (source-of submission))))

      (.assertEqual self (.get result "status") "passed" (.get result "error"))
      (.assertTrue self revision-prompts "The worker did not request an edit")
      (setv inputs (lfor prompt revision-prompts (json.loads (get (.split prompt "\n" 2) 2))))
      (for [request inputs]
        (.assertIn self "Use the blue offline fixture." (get request "goal"))
        (.assertNotIn self notice (get request "goal")))
      (.assertTrue self (any (gfor request inputs envelope (get request "mail") (in notice envelope))) "The unrelated notice was delivered to the worker's inbox.")
      (setv returned (get result "returned_repository")
            fork (Path (get returned "root")) tip (get returned "commit")
            checks (get result "attempts" -1)
            acceptance (get checks "acceptance" "modules" "test_offline_readiness")
            regressions (get checks "regressions"))
      (.assertNotEqual self (.resolve fork) (.resolve root))
      (.assertNotEqual self tip base)
      (.assertEqual self (git fork "rev-parse" "HEAD") tip)
      (.assertIn self "Verify readiness" (git fork "show" (+ tip ":TODO.md")))
      (.assertTrue self (get acceptance "passed"))
      (.assertEqual self (get acceptance "tests") 1)
      (.assertTrue self (get regressions "passed"))
      (.assertEqual self (get regressions "tests") (get result "baseline" "tests") 1))))