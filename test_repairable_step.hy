(import operator proc prog_live unittest)
(import contextlib [closing])
(import prog_checkpoint [freeze])
(import prog_eval [FuelExhausted Need compile-prog read-prog start])
(import prog_store [Space])
(import releases [open-store])

(defn checked [source caps [fuel 4096]]
  (compile-prog (read-prog source) caps fuel))

(defn repair-adapter [case]
  (setv adapter (getattr prog_live "repairable" None))
  (.assertTrue case (callable adapter) "Missing the live repair-point adapter.")
  adapter)

(defclass RepairableStepTests [unittest.TestCase]
  (defn test-repair-inside-a-running-skill [self]
    (setv repairable (repair-adapter self) effects []
          pure {"+" operator.add "-" operator.sub "div" operator.floordiv}
          broken (checked "(defprog score-step [x] (div x (- x x)))" pure)
          step (repairable "repair-score" broken ZeroDivisionError)
          app (checked "(defprog app [x] (emit \"caller\") (let [n (+ x 2)] (+ n (need \"score\" n))))"
                       {"+" operator.add "need" Need "emit" effects.append}))
    (with [db (closing (open-store ":memory:"))]
      (setv services (Space db {"+" operator.add "emit" effects.append "step" step})
            skill (.commit services
                    "(defprog score [x] (emit \"skill\") (let [offset 3] (+ offset (step x))))")
            space (Space db pure)
            process (proc.launch app [10] :services {"score" skill})
            initial (proc.observe process)
            first-id (get initial "request" "id"))
      (.assertNotIn self "failure" (get initial "request"))
      (proc.serve! process first-id skill.id)
      (setv waiting (proc.observe process) request (get waiting "request")
            repair-id (get request "id"))
      (.assertEqual self (get waiting "status") "waiting")
      (.assertEqual self (get waiting "id") (get initial "id"))
      (.assertNotEqual self repair-id first-id)
      (.assertEqual self (get request "name") "repair-score")
      (.assertEqual self (tuple (get request "args")) #(12))
      (.assertIn self "ZeroDivisionError" (get request "failure"))
      (.assertEqual self effects ["caller" "skill"])
      (.authorize space "repair" "repair-score" "score-cases"
        (fn [rev] (= [(rev 0) (rev 12)] [1 13])))
      (defn apply-repair [source]
        (proc.handle! process repair-id
          (fn [pending] (prog_live.resolve-need pending space "repair" (fn [_] source)))))
      (with [(.assertRaises self ValueError)]
        (apply-repair "(defprog repair-score [x] (+ x 2))"))
      (.assertEqual self (proc.observe process) waiting)
      (apply-repair "(defprog repair-score [x] (+ x 1))")
      (.assertEqual self (get (proc.observe process) "id") (get initial "id"))
      (.assertEqual self (proc.result process) 28)
      (.assertEqual self effects ["caller" "skill"])
      (.assertIsNotNone self (.active space "repair" "repair-score"))
      (with [(.assertRaises self ValueError)]
        (apply-repair "(defprog repair-score [x] (+ x 1))"))))

  (defn test-success-other-errors-and-fuel [self]
    (setv repairable (repair-adapter self)
          value [] normal (repairable "fix" (fn [x] x) ZeroDivisionError)
          wrong (repairable "fix" (fn [] (raise (KeyError "unrelated"))) ZeroDivisionError)
          burn (checked "(defprog burn [n] (if (= n 0) 0 (+ n (burn (- n 1)))))"
                        {"=" operator.eq "+" operator.add "-" operator.sub})
          bounded (checked "(defprog run [] (step 80))"
                           {"step" (repairable "fix" burn RuntimeError)} 25))
    (.assertIs self (normal value) value)
    (with [(.assertRaises self KeyError)] (wrong))
    (with [(.assertRaises self FuelExhausted)] (start bounded)))

  (defn test-repair-request-stays-in-memory [self]
    (setv repairable (repair-adapter self)
          step (repairable "fix" (fn [x] (operator.floordiv x 0)) ZeroDivisionError)
          program (checked "(defprog run [x] (step x))" {"step" step})
          pending (start program 7))
    (with [(.assertRaisesRegex self ValueError "Need request")] (freeze pending program))
    (.assertTrue self pending.pending)
    (.assertEqual self (pending.resume 8) 8)))

