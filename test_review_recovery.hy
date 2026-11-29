(import hy unittest)
(import unittest.mock [patch])
(import proc releases review_world)

(setv applications ["first-application" "second-application"])

(defn run-demo [recover]
  ;; Observe the real calls without replacing the store or process behavior.
  (with [launches (patch.object proc "launch" :wraps proc.launch)
         stores (patch.object releases "open_store" :wraps releases.open-store)
         replies (patch.object proc (hy.mangle "reply!") :wraps proc.reply!)]
    (setv result (review_world.demo :recover recover)))
  (setv started [])
  (for [call launches.call_args_list]
    (when (>= (len call.args) 2)
      (setv args (get call.args 1))
      (when (and (isinstance args #(list tuple)) args (in (get args 0) applications))
        (.append started (get args 0)))))
  #(result started
    (lfor call stores.call_args_list (str (get call.args 0)))
    (lfor call replies.call_args_list (list (cut call.args 1 3)))))

(defn address [state]
  [(get state "id") (get state "request" "id")])

(defclass FixturePreflight [unittest.TestCase]
  (defn test_ordinary_demo_uses_the_real_store_and_process_operations [self]
    (setv [result started paths replies] (run-demo False)
          events (get result "events"))
    (.assertTrue self paths)
    (.assertEqual self started applications)
    (.assertEqual self (lfor event events (get event "kind"))
      ["activate" "open" "waiting" "selected" "rejected" "activate" "tie" "stale" "open" "waiting" "done" "done"])
    (.assertEqual self replies
      [[(get events 9 "state" "request" "id") 8]
       [(get events 2 "state" "request" "id") 8]])
    (.assertEqual self [(get result "old-result") (get result "new-result")] ["reject" "accept"])))

(defclass ReviewRecovery [unittest.TestCase]
  (defn test_reopen_restores_wait_without_relaunching_application [self]
    (setv [result started paths replies] (run-demo True))
    (.assertEqual self started applications "Recovery relaunched an application instead of restoring its wait")
    (.assertGreaterEqual self (len paths) 2 "Recovery did not reopen the database through releases.open-store")
    (.assertNotIn self (get paths 0) ["" ":memory:"])
    (.assertIn self (get paths 0) (cut paths 1 None))

    (setv events (get result "events"))
    (.assertEqual self (lfor event events (get event "kind"))
      ["activate" "open" "waiting" "checkpoint" "selected" "rejected" "activate" "tie" "stale" "restore" "open" "waiting" "done" "done"])
    (.assertEqual self (lfor event events :if (= (get event "kind") "open") (get event "candidate")) applications)

    (setv original (get events 2 "state")
          restored (get events 9)
          newer (get events 11)
          old-state (get restored "state")
          new-state (get newer "state")
          [old-process old-request] (address old-state)
          [new-process new-request] (address new-state)
          new-done (get events 12)
          old-done (get events 13))
    (.assertEqual self (get restored "from-address") (address original))
    (.assertNotEqual self old-process new-process)
    (.assertNotEqual self old-request new-request)
    (.assertNotEqual self (get result "old-revision") (get result "new-revision"))
    (.assertEqual self replies [[new-request 8] [old-request 8]])
    (for [[waiting done candidate revision verdict]
          [[restored old-done "first-application" (get result "old-revision") "reject"]
           [newer new-done "second-application" (get result "new-revision") "accept"]]]
      (.assertEqual self (get waiting "state" "status") "waiting")
      (.assertEqual self (get waiting "state" "request" "name") "trial")
      (.assertEqual self (list (get waiting "state" "request" "args")) [candidate])
      (.assertEqual self [(get waiting "revision") (get done "revision")] [revision revision])
      (.assertEqual self (get done "state" "id") (get waiting "state" "id"))
      (.assertEqual self (get done "state" "status") "done")
      (.assertEqual self (get done "state" "result") verdict))
    (.assertEqual self [(get result "old-result") (get result "new-result")] ["reject" "accept"])))
