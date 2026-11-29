(import hy operator proc unittest)
(import concurrent.futures [ThreadPoolExecutor])
(import contextlib [closing])
(import prog_eval [Need Suspension compile-prog read-prog])
(import prog_live [resolve-need])
(import prog_store [Space])
(import releases [open-store])

(setv rejected #(ValueError RuntimeError TypeError))

(defn wait-id [case view name]
  (.assertEqual case (.get view "status") "waiting")
  (setv request (get view "request"))
  (.assertEqual case (.get request "name") name)
  (get request "id"))

(defclass ProcessHandleTests [unittest.TestCase]
  (defn test_retry_live_admission_then_handle_deferred_values [self]
    (setv handle (getattr proc (hy.mangle "handle!") None))
    (.assertTrue self (callable handle) "Missing proc.handle!")
    (setv effects [] seen []
          caps {"need" Need "+" operator.add "emit" effects.append}
          program (compile-prog (read-prog "(defprog app [] (let [score (need \"score\" 4)] (emit (+ score (need \"mail\")))) (emit (need \"trial\")))") caps)
          process (proc.launch program [])
          initial (proc.observe process)
          score-id (wait-id self initial "score"))
    (defn unexpected [_] (.fail self "An invalid caller reached the handler"))
    (with [pool (ThreadPoolExecutor :max_workers 1)]
      (setv attempt (.submit pool handle process score-id unexpected))
      (with [(.assertRaises self rejected)] (.result attempt)))
    (.assertEqual self (proc.observe process) initial)
    (with [(.assertRaises self rejected)] (handle process score-id (fn [_] 99)))
    (.assertEqual self (proc.observe process) initial)

    (with [db (closing (open-store ":memory:"))]
      (setv space (Space db caps))
      (.authorize space "sim" "score" "held-out" (fn [revision] (= (revision 9) 109)))
      (defn decline [pending]
        (.assertIsInstance self pending Suspension)
        (.append seen pending)
        (resolve-need pending space "sim" (fn [_] "(defprog wrong [x] x)")))
      (with [(.assertRaises self ValueError)] (handle process score-id decline))
      (.assertEqual self (proc.observe process) initial)
      (defn admit [pending]
        (.assertIs self pending (get seen 0))
        (with [(.assertRaises self rejected)] (proc.reply! process score-id 99))
        (resolve-need pending space "sim" (fn [_] "(defprog score [x] (+ x 100))")))
      (.assertIs self (handle process score-id admit) process))

    (setv waiting (proc.observe process) mail-id (wait-id self waiting "mail"))
    (with [(.assertRaises self ValueError)] (handle process score-id unexpected))
    (.assertEqual self (proc.observe process) waiting)
    (.assertEqual self effects [])
    (.assertIs self (proc.reply! process mail-id 5) process)
    (.assertEqual self effects [109])

    (setv trial-id (wait-id self (proc.observe process) "trial"))
    (defn resume-then-raise [pending]
      (.resume pending 7)
      (raise (RuntimeError "host failed after resume")))
    (handle process trial-id resume-then-raise)
    (setv failed (proc.observe process))
    (.assertEqual self (.get failed "status") "failed")
    (.assertIn self "host failed after resume" (.get failed "error" ""))
    (with [(.assertRaises self ValueError)] (proc.reply! process trial-id 8))
    (.assertEqual self (proc.observe process) failed)
    (.assertEqual self effects [109 7])))
