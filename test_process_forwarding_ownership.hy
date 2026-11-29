(import hy operator proc unittest)
(import prog_eval [Need compile-prog read-prog])

(defclass ProcessForwardingOwnershipTests [unittest.TestCase]
  (defn setUp [self]
    (setv await-child (getattr proc (hy.mangle "await-result") None))
    (.assertTrue self (callable await-child) "proc.await-result must be public")
    (setv self.child-program
          (compile-prog
            (read-prog "(defprog child [] (let [score (ask \"score\" 4) bonus (ask \"bonus\" score)] (+ score bonus)))")
            {"ask" Need "+" operator.add})
          self.parent-program
          (compile-prog
            (read-prog "(defprog parent [child] (+ 100 (await-result child)))")
            {"await-result" await-child "+" operator.add})))

  (defn wait-id [self process name args]
    (setv view (proc.observe process))
    (.assertEqual self (.get view "status") "waiting" (.get view "error"))
    (setv request (.get view "request"))
    (.assertIsInstance self request dict)
    (.assertEqual self (.get request "name") name)
    (.assertIsInstance self (.get request "args") #(list tuple))
    (.assertEqual self (list (get request "args")) args)
    (.assertIsNotNone self (.get request "id"))
    (get request "id"))

  (defn assert-done [self process value]
    (setv view (proc.observe process))
    (.assertEqual self (.get view "status") "done" (.get view "error"))
    (.assertEqual self (proc.result process) value))

  (defn finish-two-waits [self process first-id value]
    (proc.reply! process first-id 7)
    (setv second-id (.wait-id self process "bonus" [7]))
    (.assertNotEqual self first-id second-id)
    (with [(.assertRaises self ValueError)]
      (proc.reply! process first-id 999))
    (.assertEqual self (.wait-id self process "bonus" [7]) second-id)
    (proc.reply! process second-id 12)
    (.assert-done self process value))

  (defn test_competing_await_cannot_publish_a_second_forwarded_request [self]
    (setv child (proc.launch self.child-program [])
          owner (proc.launch self.parent-program [child])
          owner-id (.wait-id self owner "score" [4])
          contender (proc.launch self.parent-program [child]))
    (.assertIsNone self (.get (proc.observe contender) "request")
      "A second parent must not advertise an ID for the same child continuation")
    (.assertEqual self (.wait-id self owner "score" [4]) owner-id)
    (.finish-two-waits self owner owner-id 119))

  (defn test_direct_child_operations_leave_multilevel_wait_usable [self]
    (setv child (proc.launch self.child-program [])
          child-id (.wait-id self child "score" [4])
          middle (proc.launch self.parent-program [child])
          middle-id (.wait-id self middle "score" [4])
          owner (proc.launch self.parent-program [middle])
          owner-id (.wait-id self owner "score" [4]))
    (with [(.assertRaises self #(ValueError RuntimeError))]
      (proc.reply! child child-id 999))
    (with [(.assertRaises self #(ValueError RuntimeError))]
      (proc.fail! child child-id "not the forwarding owner"))
    (.assertEqual self (.wait-id self child "score" [4]) child-id)
    (.assertEqual self (.wait-id self middle "score" [4]) middle-id)
    (.assertEqual self (.wait-id self owner "score" [4]) owner-id)
    (.finish-two-waits self owner owner-id 219)
    (.assert-done self middle 119)
    (.assert-done self child 19))

  (defn test_failing_owner_retires_its_id_and_releases_child [self]
    (setv child (proc.launch self.child-program [])
          child-id (.wait-id self child "score" [4])
          owner (proc.launch self.parent-program [child])
          owner-id (.wait-id self owner "score" [4]))
    (proc.fail! owner owner-id "review cancelled")
    (setv view (proc.observe owner))
    (.assertEqual self (.get view "status") "failed")
    (.assertIsNone self (.get view "request"))
    (with [(.assertRaises self ValueError)]
      (proc.reply! owner owner-id 999))
    (.assertEqual self (.wait-id self child "score" [4]) child-id)
    (.finish-two-waits self child child-id 19)))
