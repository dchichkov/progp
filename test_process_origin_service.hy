(import hy operator proc unittest)
(import prog_eval [Need compile-prog read-prog])
(import prog_store [Space])
(import releases [open-store])

(defclass ProcessOriginServiceTests [unittest.TestCase]
  (defn setUp [self]
    (setv await-child (getattr proc (hy.mangle "await-result") None))
    (.assertTrue self (callable await-child) "proc.await-result must be public")
    (setv self.calls [] self.deliveries [])
    (defn record [binding amount]
      (.append self.calls #(binding amount))
      (+ amount (get {"child" 30 "middle" 40 "outer" 50} binding)))
    (defn finish [value]
      (.append self.deliveries value)
      (+ value 1))
    (setv db (open-store ":memory:"))
    (.addCleanup self db.close)
    (setv space (Space db {"record" record})
          self.child-pin (.commit space (read-prog "(defprog rate [amount] (record \"child\" amount))"))
          self.middle-pin (.commit space (read-prog "(defprog rate [amount] (record \"middle\" amount))"))
          self.outer-pin (.commit space (read-prog "(defprog rate [amount] (record \"outer\" amount))"))
          self.caller (compile-prog
            (read-prog "(defprog caller [amount] (finish (ask \"rate\" amount)))")
            {"finish" finish "ask" Need})
          self.relay (compile-prog
            (read-prog "(defprog relay [child increment] (+ increment (await-result child)))")
            {"await-result" await-child "+" operator.add})))

  (defn wait-id [self process]
    (setv view (proc.observe process))
    (.assertEqual self (.get view "status") "waiting" (.get view "error"))
    (setv request (.get view "request"))
    (.assertIsInstance self request dict)
    (.assertEqual self (.get request "name") "rate")
    (.assertIsInstance self (.get request "args") #(tuple list))
    (.assertEqual self (tuple (get request "args")) #(7))
    (.assertIsInstance self (.get request "id") str)
    (get request "id"))

  (defn chain [self child-services middle-services outer-services]
    (setv child (proc.launch self.caller [7] child-services)
          middle (proc.launch self.relay [child 10] middle-services)
          outer (proc.launch self.relay [middle 100] outer-services)
          processes [child middle outer]
          ids (lfor process processes (.wait-id self process)))
    (.assertEqual self (len (set ids)) 3)
    #(processes ids))

  (defn assert-untouched [self processes ids]
    (.assertEqual self (lfor process processes (.wait-id self process)) ids)
    (.assertEqual self self.calls [])
    (.assertEqual self self.deliveries []))

  (defn assert-result [self process expected]
    (setv view (proc.observe process))
    (.assertEqual self (.get view "status") "done" (.get view "error"))
    (.assertIsNone self (.get view "request"))
    (.assertEqual self (proc.result process) expected))

  (defn serve-child [self processes ids]
    (setv [child middle outer] processes outer-id (get ids 2))
    (try
      (proc.serve! outer outer-id self.child-pin.id)
      (except [error Exception]
        (.fail self f"The outer request ID must accept the originating child pin: {error}")))
    (.assert-result self child 38)
    (.assert-result self middle 48)
    (.assert-result self outer 148)
    (with [(.assertRaises self ValueError)]
      (proc.serve! outer outer-id self.child-pin.id))
    (.assert-result self outer 148)
    (.assertEqual self self.calls [#("child" 7)])
    (.assertEqual self self.deliveries [37]))

  (defn test_child_pin_is_visible_through_two_unbound_relays [self]
    (setv [processes ids] (.chain self {"rate" self.child-pin} {} {}))
    (with [(.assertRaises self ValueError)]
      (proc.serve! (get processes 2) (get ids 2) self.outer-pin.id))
    (.assert-untouched self processes ids)
    (.serve-child self processes ids))

  (defn test_child_pin_wins_without_bypassing_public_id_or_ownership [self]
    (setv [processes ids] (.chain self {"rate" self.child-pin}
                                     {"rate" self.middle-pin} {"rate" self.outer-pin})
          [child middle outer] processes
          [child-id middle-id outer-id] ids)
    (with [(.assertRaises self ValueError)]
      (proc.serve! outer middle-id self.child-pin.id))
    (with [(.assertRaises self RuntimeError)]
      (proc.serve! child child-id self.child-pin.id))
    (with [(.assertRaises self RuntimeError)]
      (proc.serve! middle middle-id self.child-pin.id))
    (for [parent-pin [self.outer-pin self.middle-pin]]
      (with [(.assertRaises self ValueError)]
        (proc.serve! outer outer-id parent-pin.id))
      (.assert-untouched self processes ids))
    (.serve-child self processes ids))

  (defn test_parent_pin_is_not_a_fallback_for_an_unbound_child [self]
    (setv [processes ids] (.chain self {} {"rate" self.middle-pin} {"rate" self.outer-pin}))
    (with [(.assertRaises self ValueError)]
      (proc.serve! (get processes 2) (get ids 2) self.outer-pin.id))
    (.assert-untouched self processes ids))

  (defn test_local_serve_and_reply [self]
    (setv served (proc.launch self.caller [7] {"rate" self.child-pin})
          replied (proc.launch self.caller [7]))
    (proc.serve! served (.wait-id self served) self.child-pin.id)
    (.assert-result self served 38)
    (proc.reply! replied (.wait-id self replied) 9)
    (.assert-result self replied 10)
    (.assertEqual self self.calls [#("child" 7)])
    (.assertEqual self self.deliveries [37 9])))
