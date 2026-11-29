(import hy proc unittest)
(import prog_eval [Need compile-prog read-prog])

(defclass ProcessForwardedCancelTests [unittest.TestCase]
  (defn setUp [self]
    (setv await-child (getattr proc (hy.mangle "await-result") None)
          self.cancel-process (getattr proc (hy.mangle "cancel!") None)
          self.effects [])
    (.assertTrue self (callable await-child) "proc.await-result must be public")
    (.assertTrue self (callable self.cancel-process) "proc.cancel! must be public")
    (defn open-request [name amount]
      (.append self.effects #("open" name amount))
      (Need name amount))
    (defn finish-child [value]
      (.append self.effects #("child-finished" value))
      (+ value 12))
    (defn finish-parent [value]
      (.append self.effects #("parent-finished" value))
      (+ value 100))
    (setv self.child-program
          (compile-prog
            (read-prog "(defprog child [] (finish (open-request \"score\" 4)))")
            {"open-request" open-request "finish" finish-child})
          self.parent-program
          (compile-prog
            (read-prog "(defprog parent [child] (finish (await-result child)))")
            {"await-result" await-child "finish" finish-parent})))

  (defn wait-id [self process]
    (setv view (proc.observe process))
    (.assertEqual self (.get view "status") "waiting" (.get view "error"))
    (setv request (.get view "request"))
    (.assertIsInstance self request dict)
    (.assertEqual self (.get request "name") "score")
    (.assertIsInstance self (.get request "args") #(list tuple))
    (.assertEqual self (list (.get request "args")) [4])
    (.assertIsInstance self (.get request "id") str)
    (.get request "id"))

  (defn assert-retired [self process request-id]
    (setv view (proc.observe process))
    (.assertEqual self (.get view "status") "cancelled" (.get view "error"))
    (.assertIsNone self (.get view "request"))
    (with [(.assertRaises self ValueError)]
      (proc.reply! process request-id 999)))

  (defn check-forwarded-cancel [self checked]
    (setv child (proc.launch self.child-program [])
          child-id (.wait-id self child)
          parent (proc.launch self.parent-program [child])
          parent-id (.wait-id self parent))
    (with [(.assertRaises self RuntimeError)]
      (self.cancel-process child child-id))
    (.assertEqual self (.wait-id self parent) parent-id)
    (if checked
      (do
        (setv supervisor-program
              (compile-prog
                (read-prog "(defprog supervisor [parent request-id] (let [retired (cancel parent request-id)] 42))")
                {"cancel" self.cancel-process})
              supervisor (proc.launch supervisor-program [parent parent-id])
              view (proc.observe supervisor))
        (.assertEqual self (.get view "status") "done" (.get view "error"))
        (.assertEqual self (proc.result supervisor) 42))
      (try
        (self.cancel-process parent parent-id)
        (except [err AttributeError]
          (.fail self (+ "proc.cancel! must retire a forwarded wait without raising AttributeError: " (str err))))))
    (.assert-retired self parent parent-id)
    (.assertEqual self self.effects [#("open" "score" 4)])
    (.assertEqual self (.wait-id self child) child-id)
    (proc.reply! child child-id 7)
    (setv view (proc.observe child))
    (.assertEqual self (.get view "status") "done" (.get view "error"))
    (.assertIsNone self (.get view "request"))
    (.assertEqual self (proc.result child) 19)
    (with [(.assertRaises self ValueError)]
      (proc.reply! child child-id 999))
    (.assertEqual self (.get (proc.observe parent) "status") "cancelled")
    (.assertEqual self self.effects [#("open" "score" 4) #("child-finished" 7)]))

  (defn test_cancel_releases_original_child_wait [self]
    (.check-forwarded-cancel self False))

  (defn test_checked_supervisor_can_cancel_forwarding_parent [self]
    (.check-forwarded-cancel self True))

  (defn test_ordinary_cancel_retires_wait_without_continuation [self]
    (setv child (proc.launch self.child-program [])
          child-id (.wait-id self child))
    (self.cancel-process child child-id)
    (.assert-retired self child child-id)
    (.assertEqual self self.effects [#("open" "score" 4)])))
