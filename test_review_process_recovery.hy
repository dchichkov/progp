(import inspect unittest review_world)

(defclass ReviewProcessRecoveryTest [unittest.TestCase]
  (defn test_restored_review_uses_its_pinned_reviewer [self]
    (self.assertIn "recover" (. (inspect.signature review_world.demo) parameters)
      "review_world.demo must expose the checkpoint-and-restore run via :recover")
    (setv run (review_world.demo :recover True)
          old (get run "old-revision")
          new (get run "new-revision")
          events (get run "events"))
    (self.assertNotEqual old new)
    (self.assertEqual [(get run "old-result") (get run "new-result")]
                      ["reject" "accept"])

    (setv milestones [["waiting" old] ["checkpoint" old]
                      ["activate" new] ["restore" old] ["done" old]]
          markers (lfor event events [(.get event "kind") (.get event "revision")]))
    (self.assertEqual (lfor marker markers :if (in marker milestones) marker)
                      milestones)
    (setv restored (get (get events (.index markers ["restore" old])) "state")
          request (get restored "request"))
    (self.assertEqual (get restored "status") "waiting")
    (self.assertEqual (get request "name") "trial")
    (self.assertEqual (list (get request "args")) ["first-application"])
    (self.assertEqual (lfor event events :if (= (get event "kind") "done")
                        (get event "reply"))
                      [8 8])
    (self.assertEqual (lfor event events :if (= (get event "kind") "open")
                        (get event "candidate"))
                      ["first-application" "second-application"])))

(when (= __name__ "__main__")
  (unittest.main))
