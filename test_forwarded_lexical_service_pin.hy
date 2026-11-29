(import operator proc unittest)
(import prog_eval [Need compile-prog read-prog])
(import prog_store [Space])
(import releases [open-store])

(defclass ForwardedLexicalServicePinTests [unittest.TestCase]
  (defn test_outer_request_exposes_the_issuing_pin [self]
    (setv arithmetic {"+" operator.add}
          factory (compile-prog (read-prog "(defprog bind-rate [offset] (fn [amount] (+ offset amount)))") arithmetic)
          caller (compile-prog (read-prog "(defprog caller [amount] (ask \"rate\" amount))") {"ask" Need})
          relay (compile-prog (read-prog "(defprog relay [child increment] (+ increment (await-result child)))") {"+" operator.add "await-result" proc.await-result})
          db (open-store ":memory:"))
    (.addCleanup self db.close)
    (setv space (Space db arithmetic)
          middle-pin (.commit space (read-prog "(defprog rate [amount] 900)"))
          outer-pin (.commit space (read-prog "(defprog rate [amount] 901)"))
          stored (.commit space (read-prog "(defprog rate [amount] (+ amount 80))")))

    (defn make-chain [handler]
      (setv child (proc.launch caller [7] {"rate" handler})
            middle (proc.launch relay [child 10] {"rate" middle-pin})
            outer (proc.launch relay [middle 100] {"rate" outer-pin}))
      (.assertEqual self (.get (proc.observe middle) "services") {"rate" middle-pin.id})
      outer)

    (defn serve-from-outer [outer expected]
      (setv view (proc.observe outer))
      (.assertEqual self (.get view "status") "waiting" (.get view "error"))
      (.assertEqual self (.get view "services") {"rate" outer-pin.id})
      (setv request (.get view "request"))
      (.assertIsInstance self request dict)
      (.assertEqual self (.get request "name") "rate")
      (setv request-id (.get request "id"))
      (.assertIsInstance self request-id str)
      (.assertIn self "service-id" request "The forwarded request must expose its issuing service pin")
      (setv pin (get request "service-id"))
      (.assertIsInstance self pin str)
      (.assertNotIn self pin [middle-pin.id outer-pin.id])
      (with [(.assertRaises self ValueError)]
        (proc.serve! outer request-id outer-pin.id))

      (setv (get request "id") "changed"
            (get request "service-id") outer-pin.id
            (get view "services" "rate") pin
            fresh (proc.observe outer))
      (.assertEqual self (.get fresh "services") {"rate" outer-pin.id})
      (setv fresh-request (.get fresh "request"))
      (.assertIsInstance self fresh-request dict)
      (.assertEqual self (.get fresh-request "id") request-id)
      (.assertEqual self (.get fresh-request "service-id") pin)
      (try
        (proc.serve! outer request-id pin)
        (except [error Exception]
          (.fail self f"Serving with the advertised pin failed: {error}")))
      (setv done (proc.observe outer))
      (.assertEqual self (.get done "status") "done" (.get done "error"))
      (.assertEqual self (proc.result outer) expected)
      (with [(.assertRaises self ValueError)]
        (proc.serve! outer request-id pin))
      pin)

    (setv captures [])
    (for [offset [30 60]]
      (setv maker (proc.launch factory [offset])
            view (proc.observe maker))
      (.assertEqual self (.get view "status") "done" (.get view "error"))
      (.append captures (proc.result maker)))
    (setv first-pin (serve-from-outer (make-chain (get captures 0)) 147)
          second-pin (serve-from-outer (make-chain (get captures 1)) 177))
    (.assertNotEqual self first-pin second-pin)
    (.assertEqual self (serve-from-outer (make-chain stored) 197) stored.id)))
