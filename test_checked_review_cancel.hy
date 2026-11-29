(import hy proc unittest)
(import pathlib [Path])
(import prog_eval [Need compile-prog read-prog])

(defclass CheckedReviewCancelTests [unittest.TestCase]
  (defn test_checked_supervisor_cancels_only_the_current_review_wait [self]
    (setv cancel (getattr proc (hy.mangle "cancel!") None))
    (.assertTrue self (callable cancel) "Missing proc.cancel!")

    (setv source (.with_name (Path __file__) "reviewed.arti")
          reviewed (compile-prog (read-prog (.read_text source :encoding "utf-8")) {})
          reviewer (compile-prog
                     (read-prog "(defprog reviewer [candidate] (ask \"trial\" (ask \"prepare-trial\" candidate)))")
                     {"ask" Need})
          supervisor (compile-prog
                       (read-prog "(defprog supervisor [review request-id] (cancel review request-id))")
                       {"cancel" cancel})
          decisions [])
    (defn decide [candidate score]
      (.append decisions #(candidate score))
      (>= score candidate))
    (defn request-id [view name]
      (.assertEqual self (.get view "status") "waiting")
      (setv request (get view "request"))
      (.assertEqual self (.get request "name") name)
      (get request "id"))
    (defn open-trial []
      (setv review (proc.launch reviewed [8 reviewer decide])
            prior-id (request-id (proc.observe review) "prepare-trial"))
      (proc.reply! review prior-id 8)
      #(review prior-id))

    (setv #(review stale-id) (open-trial)
          waiting (proc.observe review)
          trial-id (request-id waiting "trial"))
    (.assertNotEqual self stale-id trial-id)
    (with [(.assertRaises self ValueError)]
      (cancel review stale-id))
    (.assertEqual self (proc.observe review) waiting)

    (proc.launch supervisor [review trial-id])
    (.assertEqual self (.get (proc.observe review) "status") "cancelled")
    (with [(.assertRaises self ValueError)]
      (proc.reply! review trial-id 9))
    (.assertEqual self (.get (proc.observe review) "status") "cancelled")
    (.assertEqual self decisions [])

    (setv #(control _) (open-trial))
    (proc.reply! control (request-id (proc.observe control) "trial") 9)
    (.assertIs self (proc.result control) True)
    (.assertEqual self decisions [#(8 9)])))
