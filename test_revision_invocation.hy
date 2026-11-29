(import operator unittest)
(import contextlib [closing])
(import prog_eval)
(import prog_eval [FuelExhausted Need Suspension compile-prog read-prog])
(import prog_store [Space])
(import releases [open-store])

(setv worker-form (read-prog #[lisp[
  (defprog worker [x]
    (emit "worker")
    (let [answer (need "answer" x)]
      (burn 7)
      (+ x answer)))
  ]lisp])
  caller-form (read-prog #[lisp[
  (defprog caller [work x]
    (emit "before")
    (burn 7)
    (let [base (+ x 10)]
      (let [invoke (fn [n] (+ base (work n)))]
        (let [value (invoke x)]
          (emit "after")
          value))))
  ]lisp]))

(defclass RevisionInvocationTests [unittest.TestCase]
  (defn check-suspension [self invoke name args]
    (try
      (setv state (invoke))
      (except [error [TypeError RuntimeError]]
        (.fail self (.format "Expected a checked suspension for {}, got {!r}" name error))))
    (.assertIsInstance self state Suspension)
    (.assertTrue self state.pending)
    (.assertIsInstance self state.request Need)
    (.assertEqual self state.request.name name)
    (.assertEqual self (tuple state.request.args) args)
    state)

  (defn finish [self state result events expected]
    (.assertEqual self (.resume state 7) result)
    (.assertFalse self state.pending)
    (with [(.assertRaises self RuntimeError)]
      (.resume state 7))
    (.assertEqual self events expected))

  (defn test_stored_and_compiled_programs_share_checked_invocation_boundaries [self]
    (.assertTrue self (callable (getattr prog_eval "start" None)))
    (setv events []
          burn (compile-prog
                 (read-prog "(defprog burn [n] (if (= n 0) 0 (burn (- n 1))))")
                 {"=" operator.eq "-" operator.sub})
          caps {"emit" events.append "need" Need "+" operator.add "burn" burn}
          caller (compile-prog caller-form caps)
          limited (compile-prog caller-form caps 160)
          requester (compile-prog (read-prog #[lisp[
            (defprog requester [x]
              (emit "before")
              (let [value (+ 13 (need "worker" x))]
                (emit "after")
                value))
            ]lisp]) caps))
    (defn via-host [work x]
      (.append events "host")
      (work x))
    (setv host-caller (compile-prog
                       (read-prog "(defprog host-caller [work x] (via-host work x))")
                       {"via-host" via-host}))
    (with [db (closing (open-store ":memory:"))]
      (setv space (Space db caps)
            stored (.commit space worker-form))
      (.assertIsInstance self stored tuple)
      (for [[kind work] [["compiled" (compile-prog worker-form caps)] ["stored" stored]]]
        (with [(.subTest self :kind kind :boundary "start")]
          (.clear events)
          (setv state (.check-suspension self (fn [] (prog_eval.start work 3)) "answer" #(3)))
          (.assertEqual self events ["worker"])
          (.finish self state 10 events ["worker"]))
        (with [(.subTest self :kind kind :boundary "apply")]
          (.clear events)
          (setv state (.check-suspension self (fn [] (prog_eval.start caller work 3)) "answer" #(3)))
          (.assertEqual self events ["before" "worker"])
          (.finish self state 23 events ["before" "worker" "after"]))
        (with [(.subTest self :kind kind :boundary "Suspension.call")]
          (.clear events)
          (setv pending (.check-suspension self (fn [] (prog_eval.start requester 3)) "worker" #(3)))
          (.assertTrue self (callable (getattr pending "call" None)))
          (with [(.assertRaises self TypeError)]
            (.call pending work))
          (.assertTrue self pending.pending)
          (.assertEqual self events ["before"])
          (setv state (.check-suspension self (fn [] (.call pending work 3)) "answer" #(3)))
          (.assertFalse self pending.pending)
          (.assertEqual self events ["before" "worker"])
          (.finish self state 23 events ["before" "worker" "after"]))
        (with [(.subTest self :kind kind :boundary "remaining fuel")]
          (.clear events)
          ;; Either burn fits on its own; together they exceed the caller's fuel.
          (setv state (.check-suspension self (fn [] (prog_eval.start limited work 3)) "answer" #(3)))
          (with [(.assertRaises self FuelExhausted)]
            (.resume state 7))
          (.assertFalse self state.pending)
          (.assertEqual self events ["before" "worker"]))
        (with [(.subTest self :kind kind :boundary "host callback")]
          (.clear events)
          (with [(.assertRaises self RuntimeError)]
            (prog_eval.start host-caller work 3))
          (.assertEqual self events ["host" "worker"]))))))
