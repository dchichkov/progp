(import hy operator proc unittest)
(import prog_eval [Need compile-prog read-prog])

(defclass ProcessAwaitResultTests [unittest.TestCase]
  (defn wait-id [self process name expected-args]
    (setv view (proc.observe process))
    (.assertEqual self (.get view "status") "waiting" (.get view "error"))
    (setv request (.get view "request"))
    (.assertIsInstance self request dict)
    (.assertEqual self (.get request "name") name)
    (setv args (.get request "args") request-id (.get request "id"))
    (.assertIsInstance self args #(list tuple))
    (.assertEqual self (list args) expected-args)
    (.assertIsNotNone self request-id)
    request-id)

  (defn test_checked_parent_awaits_child_through_two_requests [self]
    (setv await-result (getattr proc (hy.mangle "await-result") None))
    (.assertTrue self (callable await-result) "proc.await-result must be a public capability")
    (setv opened []
          child (compile-prog
                  (read-prog "(defprog child [] (let [opening (record \"child-open\") score (ask \"score\" 4) bonus (ask \"bonus\" score)] (+ score bonus)))")
                  {"record" opened.append "ask" Need "+" operator.add})
          parent (compile-prog
                   (read-prog "(defprog parent [child argv] (+ 100 (await-result (launch child argv))))")
                   {"launch" proc.launch "await-result" await-result "+" operator.add})
          process (proc.launch parent [child []])
          first-id (.wait-id self process "score" [4]))
    (.assertEqual self opened ["child-open"])
    (proc.reply! process first-id 7)
    (setv second-id (.wait-id self process "bonus" [7]))
    (.assertNotEqual self first-id second-id)
    (with [(.assertRaises self ValueError)]
      (proc.reply! process first-id 999))
    (.assertEqual self (.wait-id self process "bonus" [7]) second-id)
    (proc.reply! process second-id 12)
    (setv done (proc.observe process))
    (.assertEqual self (.get done "status") "done" (.get done "error"))
    (.assertEqual self (proc.result process) 119)
    (.assertEqual self opened ["child-open"])))
