(import unittest proc)
(import contextlib [closing])
(import prog_eval [Need read-prog])
(import prog_store [Space])
(import releases [open-store])

(setv worker-source "(defprog worker [] (need \"score\" 8))")

(defclass LexicalProcessServiceTests [unittest.TestCase]
  (defn test_stored_supervisor_pins_each_factory_closure [self]
    (with [db (closing (open-store ":memory:"))]
      (setv space (Space db {"need" Need "launch" proc.launch "bindings" dict})
            worker (.commit space (read-prog worker-source))
            supervisor (.commit space (read-prog "(defprog supervisor [worker left right]
              (let [make-handler (fn [score] (fn [reading] score))]
                [(launch worker [] (bindings [[\"score\" (make-handler left)]]))
                 (launch worker [] (bindings [[\"score\" (make-handler right)]]))]))"))
            parent (proc.launch supervisor [worker 17 29])
            started (proc.observe parent))
      (.assertEqual self (.get started "status") "done"
        (+ "The stored supervisor must be able to pin lexical service handlers: "
           (repr (.get started "error"))))
      (setv children (proc.result parent))
      (.assertEqual self (len children) 2)
      (.assertIsNot self (get children 0) (get children 1))
      (for [[child expected] (zip children [17 29])]
        (setv waiting (proc.observe child))
        (.assertEqual self (.get waiting "status") "waiting" (.get waiting "error"))
        (setv request (get waiting "request")
              service-id (.get (.get waiting "services" {}) "score"))
        (.assertEqual self (get request "name") "score")
        (.assertEqual self (tuple (get request "args")) #(8))
        (.assertIsInstance self service-id str "The pinned closure needs a public dispatch ID")
        (proc.serve! child (get request "id") service-id)
        (setv finished (proc.observe child))
        (.assertEqual self (.get finished "status") "done" (.get finished "error"))
        (.assertEqual self (proc.result child) expected))))

  (defn test_stored_revision_still_dispatches_and_host_callable_is_rejected [self]
    (with [db (closing (open-store ":memory:"))]
      (setv space (Space db {"need" Need})
            worker (.commit space (read-prog worker-source))
            handler (.commit space (read-prog "(defprog score [reading] reading)")))
      (with [(.assertRaises self ValueError)]
        (proc.launch worker [] {"score" (fn [reading] reading)}))
      (setv child (proc.launch worker [] {"score" handler})
            waiting (proc.observe child))
      (.assertEqual self (.get waiting "status") "waiting" (.get waiting "error"))
      (.assertEqual self (get waiting "services" "score") handler.id)
      (proc.serve! child (get waiting "request" "id") handler.id)
      (setv finished (proc.observe child))
      (.assertEqual self (.get finished "status") "done" (.get finished "error"))
      (.assertEqual self (proc.result child) 8))))
