(import inspect json unittest)
(import pathlib [Path])
(import tempfile [TemporaryDirectory])
(import unittest.mock [patch])
(import git_publish [git])
(import project_fixture [check-fixture])
(import project_review_trial)

(defn run-fixture [case entry]
  (with [scratch (TemporaryDirectory)
         _ (patch "project_agent.check_project" :side-effect check-fixture)
         _ (patch "project_ci.check_project" :side-effect check-fixture)]
    (setv out (Path scratch))
    (entry out)
    (setv path (/ out "receipt.json"))
    (.assertTrue case (.is-file path) "The project trial must write receipt.json")
    (setv receipt (json.loads (.read-text path :encoding "utf-8"))
          project (get receipt "project")
          score (get project "review" "score"))
    (.assertTrue case (get project "ci" "published" "passed"))
    (.assertEqual case (get project "commit")
      (git (/ out "project") "rev-parse" (+ "refs/heads/" (get project "branch"))))
    (.assertIs case (type score) int)
    #(score (get receipt "world"))))

(defclass FixturePreflight [unittest.TestCase]
  (defn test_default_entry_runs_and_publishes_the_git_fixture [self]
    (setv [score world] (run-fixture self project_review_trial.demo)
          events (get world "events"))
    (.assertEqual self
      (lfor event events :if (= (.get event "kind") "supplied") (.get event "score"))
      [score])
    (.assertEqual self
      (lfor event events :if (in (.get event "kind") ["checkpoint" "restore"]) event)
      [] "Recovery must remain opt-in")))

(defclass ProjectReviewTrialRecoveryTests [unittest.TestCase]
  (defn test_published_score_reaches_restored_and_successor_reviewers [self]
    (.assertIn self "recover" (. (inspect.signature project_review_trial.demo) parameters)
      "Expose recovery via project_review_trial.demo(out, :recover True)")
    (setv [score world] (run-fixture self (fn [out] (project_review_trial.demo out :recover True)))
          old (get world "old-revision")
          new (get world "new-revision")
          ordered (lfor event (get world "events")
                    :if (in (.get event "kind") ["activate" "waiting" "checkpoint" "supplied" "restore" "done"])
                    event))
    (.assertNotEqual self old new)
    (.assertEqual self (lfor event ordered [(.get event "kind") (.get event "revision")])
      [["activate" old] ["waiting" old] ["checkpoint" old] ["supplied" old]
       ["activate" new] ["restore" old] ["waiting" new] ["done" new] ["done" old]])
    (setv [_ waiting checkpoint supplied _ restored _ new-done old-done] ordered
          original (.get checkpoint "process")
          resumed (.get restored "process")
          address (.get restored "from-address"))
    (.assertIsNotNone self original)
    (.assertEqual self original (.get waiting "process"))
    (.assertIsInstance self address list)
    (.assertEqual self (len address) 2)
    (.assertEqual self (get address 0) original)
    (.assertIsNotNone self resumed)
    (.assertNotEqual self resumed original)
    (.assertEqual self (.get old-done "process") resumed)
    (.assertEqual self [(.get supplied "score") (.get new-done "reply") (.get old-done "reply")]
      [score score score])
    (.assertEqual self [(get world "old-result") (get world "new-result")]
      [(if (< score 10) "reject" "accept") (if (< score 5) "reject" "accept")])))
