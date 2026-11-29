(import json os sqlite3 subprocess sysconfig unittest)
(import contextlib [closing])
(import pathlib [Path])
(import tempfile [TemporaryDirectory])
(import types [SimpleNamespace])
(import unittest.mock [patch])

(import agent_forms [source-of])
(import git_publish [git])
(import harness_evolution [familiar fixture-model repair-project])
(import prog_store [Space])
(import project_agent [experiment strategy-route])
(import project_ci [runner])
(import releases [open-store])

(setv develop-source "(defprog develop [files] (baseline! files) (select! (need \"plan-reading\")) (prove-gap!) (review! (verified-patch!)))"
      expected-plan '(milestone "Clamp readings at both endpoints." ["value.hy"] "Review the boundary cases.")
      checks ["baseline-ci" "reproduce" "acceptance-ci" "regression-ci"])

(defn plan-source [plan]
  (source-of `(defprog plan-reading [] (quote ~plan))))

(defn check-stages [output]
  (with [db (closing (sqlite3.connect (str (/ output "activity.sqlite3"))))]
    (lfor [stage] (.execute db "SELECT stage FROM project_checks ORDER BY rowid") stage)))

(defn check-fixture [tree modules]
  ;; The full suite already runs inside project CI. Execute the known fixture's
  ;; real tests in a fresh interpreter under that same isolation boundary.
  (setv python (/ (Path (sysconfig.get-path "scripts")) "python3")
        child (subprocess.run [(str python) "-B" "-m" "hy" "-c" runner #* modules]
                              :cwd tree :capture-output True :text True :timeout 60)
        [log marker summary] (.rpartition child.stdout "ARTICODER-RESULT "))
  (when (or (not marker) (not (in child.returncode [0 1])))
    (raise (RuntimeError (+ child.stderr child.stdout))))
  (| (json.loads summary) {"log" (+ child.stderr log) "code" child.returncode}))

(defclass ProjectNeed [unittest.TestCase]
  (defn setUp [self]
    (setv scratch (TemporaryDirectory) self.folder (Path scratch.name)
          self.repo (/ self.folder "repo")
          state (patch.dict os.environ {"XDG_STATE_HOME" (str (/ self.folder "state"))}))
    (.addCleanup self scratch.cleanup)
    (.start state)
    (.addCleanup self state.stop)
    (repair-project self.repo "value.hy" "x")
    (setv self.base (git self.repo "rev-parse" "main")
          db (open-store (str (/ self.folder "skills.sqlite3")))
          self.space (Space db {}) self.checked [])
    (.addCleanup self db.close)
    (.authorize self.space "qa" "plan-reading" "reading-plan-v1" self.check-plan))

  (defn check-plan [self candidate]
    (setv actual (candidate))
    (.append self.checked actual)
    (= actual expected-plan))

  (defn run-experiment [self branch developer [source develop-source]]
    (setv pinned (SimpleNamespace :id "test-develop" :source source)
          token (.set strategy-route (fn [] pinned)))
    (try
      (with [_ (patch "project_agent.check_project" :side_effect check-fixture)]
        (experiment self.repo "main" None familiar (fixture-model "value.hy" "x")
                    (/ self.folder branch) :backend "fixture" :branch branch
                    :actor "coder@progp.test" :skills [self.space "qa" developer]))
      (finally (.reset strategy-route token))))

  (defn test-need-resumes-after-baseline-and-reuses-active-revision [self]
    (setv calls [] first-id None)
    (defn developer [need]
      (.append calls [need.name (list need.args)])
      (.assertEqual self (check-stages (/ self.folder "candidate")) ["baseline-ci"])
      (plan-source expected-plan))
    (for [branch ["candidate" "repeat"]]
      (setv report (self.run-experiment branch developer))
      (.assertEqual self (get report "status") "passed" (.get report "error"))
      (.assertEqual self (get report "strategy" "revision") "test-develop")
      (.assertEqual self (get report "milestone" "claim") (str (get expected-plan 1)))
      (.assertEqual self (lfor request (get report "requests") (get request "stage")) ["test" "edit" "review"])
      (.assertEqual self (check-stages (/ self.folder branch)) checks)
      (.assertTrue self (get report "baseline" "passed"))
      (.assertTrue self (get report "red" "failed"))
      (.assertIn self "AssertionError" (or (get report "red" "log") "<empty CI output>"))
      (for [stage ["acceptance" "regressions"]]
        (.assertTrue self (get report "attempts" 0 stage "passed")))
      (.assertEqual self (get report "review" "score") 8)
      (setv commit (get report "commit") active (.active self.space "qa" "plan-reading"))
      (.assertEqual self (git self.repo "rev-parse" branch) commit)
      (.assertEqual self (git self.repo "rev-parse" (+ commit "^")) self.base)
      (.assertEqual self (.splitlines (git self.repo "diff" "--name-only" self.base commit))
                    ["test_range.hy" "value.hy"])
      (.assertIsNotNone self active)
      (.assertEqual self (active) expected-plan)
      (if (is first-id None)
          (setv first-id active.id)
          (.assertEqual self active.id first-id)))
    (.assertEqual self calls [["plan-reading" []]])
    (.assertIn self expected-plan self.checked))

  (defn assert-unpublished [self branch report]
    (.assertEqual self (get report "status") "failed")
    (.assertNotIn self "commit" report)
    (.assertFalse self (.exists (/ self.folder branch "change.patch")))
    (.assertEqual self (git self.repo "for-each-ref" "--format=branch:%(refname:short)" "refs/heads")
                  "branch:main"))

  (defn test-rejected-skill-and-forged-result-never-publish [self]
    (setv wrong '(milestone "Leave the reading unchanged." ["value.hy"] "Done.")
          rejected (self.run-experiment "rejected" (fn [_] (plan-source wrong))))
    (self.assert-unpublished "rejected" rejected)
    (.assertIn self wrong self.checked)
    (.assertIsNone self (.active self.space "qa" "plan-reading"))
    (.assertEqual self (check-stages (/ self.folder "rejected")) ["baseline-ci"])
    (.assertEqual self (get rejected "requests") [])

    (setv forged-source (+ (cut develop-source 0 -1) " \"forged patch\")")
          forged (self.run-experiment "forged" (fn [_] (plan-source expected-plan)) forged-source))
    (self.assert-unpublished "forged" forged)
    (.assertIn self "host-issued patch" (get forged "error"))
    (.assertEqual self (check-stages (/ self.folder "forged")) checks)
    (.assertEqual self (get forged "review" "score") 8)))
