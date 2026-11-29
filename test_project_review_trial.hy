(import importlib importlib.util inspect json unittest)
(import pathlib [Path])
(import tempfile [TemporaryDirectory])
(import unittest.mock [patch])
(import review_world)
(import test_project_need [check-fixture])

(defclass ProjectReviewTrialTests [unittest.TestCase]
  (defn test_one_supplied_score_reaches_both_pinned_reviewers [self]
    (.assertGreater self (len (. (inspect.signature review_world.demo) parameters)) 0
      "review_world.demo must accept a zero-argument trial supplier")
    (setv calls [])
    (defn supply []
      (.append calls True)
      10)
    (setv world (review_world.demo supply)
          finished (lfor event (get world "events") :if (= (.get event "kind") "done") event))
    (.assertEqual self calls [True])
    (.assertEqual self (lfor event finished (get event "reply")) [10 10])
    (.assertEqual self [(get world "old-result") (get world "new-result")] ["accept" "accept"]))

  (defn test_published_project_score_is_the_waiting_reviewers_reply [self]
    (.assertIsNotNone self (importlib.util.find_spec "project_review_trial")
      "Expose project_review_trial.demo(out)")
    ;; Run real nested fixture checks inside the acceptance runner's isolation.
    (with [scratch (TemporaryDirectory)
           _ (patch "project_ci.check_project" :new check-fixture)
           _ (patch "project_agent.check_project" :new check-fixture)]
      (setv out (Path scratch)
            entry (getattr (importlib.import_module "project_review_trial") "demo" None))
      (.assertTrue self (callable entry) "Expose project_review_trial.demo(out)")
      (entry out)
      (setv receipt (json.loads (.read-text (/ out "receipt.json")))
            project (get receipt "project") world (get receipt "world"))
      (.assertIsNotNone self project "Link the published commit to its project review")
      (.assertIsNotNone self world "Retain the pinned reviewers and their event order")
      (.assertIsInstance self (get project "commit") str)
      (.assertRegex self (get project "commit") "^[0-9a-f]{40}$")
      (setv score (get project "review" "score")
            old (get world "old-revision") new (get world "new-revision")
            ordered (lfor event (get world "events") :if (in (.get event "kind") ["waiting" "done"]) event))
      (.assertIs self (type score) int)
      (.assertNotEqual self old new)
      (.assertEqual self (lfor event ordered [(get event "kind") (get event "revision")])
        [["waiting" old] ["waiting" new] ["done" new] ["done" old]])
      (.assertEqual self (lfor event (cut ordered 2 None) (.get event "reply")) [score score])
      (.assertEqual self [(get world "old-result") (get world "new-result")]
        [(if (< score 10) "reject" "accept") (if (< score 5) "reject" "accept")]))))
