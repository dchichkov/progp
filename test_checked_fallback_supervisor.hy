(import unittest proc)
(import prog_eval [Need compile-prog read-prog])
(import prog_library [data library])
(import prog_store [Space])
(import releases [open-store])

(setv single-child "(fn [workers args] (await-result (launch (get workers 0) args)))")

(defclass ReviewFixture [unittest.TestCase]
  (defn setUp [self]
    (setv self.attempts [] self.decisions [] self.resumptions [])
    (defn raise-first [candidate]
      (.append self.attempts #("raising" candidate))
      (raise (ValueError "simulated worker failure")))
    (defn reject [candidate]
      (.append self.attempts #("rejecting" candidate))
      False)
    (defn unexpected [candidate]
      (.append self.attempts #("unused" candidate))
      True)
    (defn request-input [candidate]
      (.append self.attempts #("waiting" candidate))
      (Need "review-input" candidate.id))
    (defn finish-input [candidate value]
      (.append self.resumptions #(candidate value))
      value)
    (defn decide [candidate verdict]
      (.append self.decisions #(candidate verdict))
      verdict)
    (setv db (open-store ":memory:"))
    (self.addCleanup db.close)
    (setv caps {"raise-first" raise-first "reject" reject "unexpected" unexpected
                "request-input" request-input "finish-input" finish-input
                "save-decision" decide}
          space (Space db caps)
          self.candidate (space.commit (read-prog "(defprog review-candidate [] 1)"))
          self.raising (space.commit (read-prog "(defprog raising-worker [candidate] (raise-first candidate))"))
          self.rejecting (space.commit (read-prog "(defprog rejecting-worker [candidate] (reject candidate))"))
          self.unused (space.commit (read-prog "(defprog unused-worker [candidate] (unexpected candidate))"))
          self.waiting (space.commit (read-prog "(defprog waiting-worker [candidate] (finish-input candidate (request-input candidate)))"))
          self.reviewed (library "reviewed")
          self.decide (compile-prog (read-prog "(defprog decide [candidate verdict] (save-decision candidate verdict))") caps)))

  (defn checked [self source]
    (compile-prog (read-prog source)
      (| data {"launch" proc.launch "result" proc.result "await-result" proc.await-result})))

  (defn completed [self process]
    (setv view (proc.observe process))
    (self.assertEqual (get view "status") "done" (repr view))
    (proc.result process))

  (defn check-review [self supervisor workers expected-attempts]
    (setv make-reviewer (self.checked
      (+ "(defprog make-reviewer [workers] (fn [candidate] (result (launch " supervisor " [workers [candidate]]))))"))
          reviewer (self.completed (proc.launch make-reviewer [workers])))
    (self.assertIs (self.completed (proc.launch self.reviewed [self.candidate reviewer self.decide])) False)
    (self.assertEqual (len self.decisions) 1)
    (setv [[candidate verdict]] self.decisions)
    (self.assertIs candidate self.candidate)
    (self.assertIs verdict False)
    (self.assertEqual self.attempts expected-attempts))

  (defn check-wait [self supervisor workers]
    (setv starter (self.checked
      (+ "(defprog start-workers [workers candidate] (launch " supervisor " [workers [candidate]]))"))
          process (self.completed (proc.launch starter [workers self.candidate]))
          view (proc.observe process))
    (self.assertEqual (get view "status") "waiting" (repr view))
    (self.assertEqual (get view "request" "name") "review-input")
    (self.assertEqual self.attempts [#("waiting" self.candidate)])
    (self.assertEqual self.resumptions [])
    (proc.reply! process (get view "request" "id") False)
    (self.assertIs (self.completed process) False)
    (self.assertEqual self.attempts [#("waiting" self.candidate)])
    (self.assertEqual (len self.resumptions) 1)
    (setv [[candidate reply]] self.resumptions)
    (self.assertIs candidate self.candidate)
    (self.assertIs reply False)))

(defclass FixturePreflight [ReviewFixture]
  (defn test_existing_review_contract [self]
    (setv failed (proc.observe (proc.launch self.raising [self.candidate])))
    (self.assertEqual (get failed "status") "failed" (repr failed))
    (self.assertIn "simulated worker failure" (repr failed))
    (self.assertEqual self.attempts [#("raising" self.candidate)])
    (.clear self.attempts)
    (self.check-review single-child [self.rejecting] [#("rejecting" self.candidate)]))

  (defn test_existing_wait_contract [self]
    (self.check-wait single-child [self.waiting])))

(defclass CheckedFallbackSupervisor [ReviewFixture]
  (defn test_review_preserves_false_and_stops_after_second_worker [self]
    (self.assertIn "fallback-supervisor" data "An ordinary checked reviewer must resolve fallback-supervisor without a caller-supplied binding.")
    (self.check-review "(fallback-supervisor)" [self.raising self.rejecting self.unused]
      [#("raising" self.candidate) #("rejecting" self.candidate)]))

  (defn test_waiting_worker_resumes_without_failover_or_relaunch [self]
    (self.assertIn "fallback-supervisor" data "The fallback supervisor must be available to checked code.")
    (self.check-wait "(fallback-supervisor)" [self.waiting self.unused])))