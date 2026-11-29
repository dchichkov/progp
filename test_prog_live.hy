#[lisp[Continuation and store-backed live synthesis conformance tests.]lisp]

(import operator unittest)
(import contextlib [closing])
(import pathlib [Path])
(import tempfile [TemporaryDirectory])

(import prog_eval [compile-prog read-prog Need Suspension start FuelExhausted])
(import prog_live [resolve-need run-live])
(import prog_store [Space])
(import releases [open-store])

(setv rejected #(ValueError RuntimeError TypeError)
      skill-source "(defprog score [x] (+ x 100))")

(defn checked [source caps]
  (compile-prog (read-prog source) caps))

(defn assert-request [case request name args]
  (.assertIsInstance case request Need)
  (.assertEqual case request.name name)
  (.assertEqual case (tuple request.args) args))

(defn live-script [events]
  (defn emit [value]
    (.append events #("emit" value))
    value)
  (defn ask [value] (Need "score" value))
  (checked #[lisp[
    (defprog script [x]
      (emit "before")
      (let [first (emit (ask x))]
        (+ first (emit (ask (+ x 1))))))
    ]lisp] {"emit" emit "ask" ask "+" operator.add}))

(defclass EvaluatorContinuationTests [unittest.TestCase]
  (defn test-installed-skills-share-the-parent-stack-and-budget [self]
    (with [db (closing (open-store ":memory:"))]
      (setv trace [] caps {"need" Need "emit" trace.append "+" operator.add}
            space (Space db caps)
            app (checked "(defprog app [] (emit 1) (+ 2 (need \"outer\" 3)))" caps))
      (.authorize space "sim" "outer" "outer-route" (fn [r] (= r.params #("x"))))
      (.authorize space "sim" "inner" "inner-suite" (fn [r] (= (r 9) 10)))
      (setv waiting (start app))
      (with [(.assertRaises self ValueError)]
        (resolve-need waiting space "sim" (fn [_] "(defprog wrong [x] x)")))
      (.assertTrue self waiting.pending)
      (setv nested (resolve-need waiting space "sim"
                     (fn [_] "(defprog outer [x] (emit 2) (+ 4 (need \"inner\" x)))")))
      (.assertEqual self nested.request.name "inner")
      (.assertEqual self (resolve-need nested space "sim"
                           (fn [_] "(defprog inner [x] (+ x 1))")) 10)
      (.assertEqual self trace [1 2])
      (with [(.assertRaises self RuntimeError)]
        (resolve-need waiting space "sim" (fn [_] (.fail self "Double development"))))
      (.assertEqual self trace [1 2])
      (setv limited (compile-prog (read-prog "(defprog app [] (need \"inner\" 3))") caps 5))
      (with [(.assertRaises self FuelExhausted)]
        (run-live limited [] space "sim" (fn [_] (.fail self "Retained skill lost"))))))

  (defn test-effectful-failure-in-installed-skill-consumes-the-continuation [self]
    (setv events []
          paused (start (checked "(defprog app [] (need \"fail\"))" {"need" Need}))
          skill (checked "(defprog fail [] (emit 1) (abort))"
                  {"emit" events.append "abort" (fn [] (raise (ValueError "skill failed")))}))
    (with [(.assertRaises self ValueError)] (.call paused skill))
    (with [(.assertRaises self RuntimeError)] (.call paused skill))
    (.assertEqual self events [1]))

  (defn test_two_needs_preserve_lexical_values_pending_calls_and_effect_order [self]
    (setv events [])
    (defn emit [label value]
      (.append events #(label value))
      value)
    (defn ask [name #* args] (Need name #* args))
    (setv program (checked #[lisp[
      (defprog outer [x]
        (emit "before" x)
        (let [base (+ x 3)]
          (let [inner (fn [n]
                        (emit "inner" n)
                        (let [a (+ (ask "first" n base) base)]
                          (emit "between" a)
                          (+ a (emit "second-result" (ask "second" a x)))))]
            (+ (inner 5) (emit "after" base)))))
      ]lisp] {"emit" emit "ask" ask "+" operator.add}))
    (setv first (start program 10))
    (.assertIsInstance self first Suspension)
    (assert-request self first.request "first" #(5 13))
    (.assertEqual self events [#("before" 10) #("inner" 5)])

    (setv second (.resume first 20))
    (.assertIsInstance self second Suspension)
    (assert-request self second.request "second" #(33 10))
    (with [(.assertRaises self rejected)] (.resume first 99))
    (.assertEqual self events [#("before" 10) #("inner" 5) #("between" 33)])

    (.assertEqual self (.resume second 8) 54)
    (with [(.assertRaises self rejected)] (.resume second 99))
    (.assertEqual self events [#("before" 10) #("inner" 5) #("between" 33)
                               #("second-result" 8) #("after" 13)]))

  (defn test_interleaved_programs_keep_independent_continuations [self]
    (setv caps {"ask" (fn [name value] (Need name value)) "+" operator.add}
          left (checked "(defprog left [x] (+ x (ask \"left\" x)))" caps)
          right (checked "(defprog right [x] (+ (ask \"right\" x) (+ x 100)))" caps)
          plain (checked "(defprog plain [x] (+ x 1))" caps)
          a (start left 3)
          b (start right 7))
    (.assertIsInstance self a Suspension)
    (.assertIsInstance self b Suspension)
    (assert-request self a.request "left" #(3))
    (assert-request self b.request "right" #(7))
    (.assertEqual self (start plain 5) 6)
    (.assertEqual self (.resume b 10) 117)
    (.assertEqual self (.resume a 20) 23))

  (defn test_normal_call_cannot_return_a_need_or_run_past_it [self]
    (setv events []
          program (checked "(defprog ordinary [] (emit 1) (ask) (emit 2))"
                           {"emit" events.append "ask" (fn [] (Need "skill"))}))
    (with [(.assertRaises self rejected)] (program))
    (.assertEqual self events [1]))

  (defn test_resume_is_consumed_even_when_the_continuation_raises [self]
    (setv events [])
    (defn fail [value]
      (.append events value)
      (raise (RuntimeError "test callback failed")))
    (setv program (checked "(defprog attempt [] (emit 1) (fail (ask)))"
                           {"emit" events.append "fail" fail
                            "ask" (fn [] (Need "skill"))})
          pending (start program))
    (.assertIsInstance self pending Suspension)
    (.assertEqual self events [1])
    (with [(.assertRaises self rejected)] (.resume pending 2))
    (.assertEqual self events [1 2])
    (with [(.assertRaises self rejected)] (.resume pending 3))
    (.assertEqual self events [1 2]))

  (defn test_resume_and_host_callback_share_remaining_fuel [self]
    (for [tail ["(work remaining)" "(via-host work remaining)"]]
      (with [(.subTest self :tail tail)]
        (setv ticks 0 host-events [])
        (defn tick []
          (nonlocal ticks)
          (+= ticks 1)
          0)
        (defn via-host [work n]
          (.append host-events "entered")
          (setv result (work n))
          (.append host-events "returned")
          result)
        ;; Balanced recursion keeps the Python stack shallow. Calibrate against
        ;; the public default rather than assuming a cost per evaluator step.
        (setv program (checked (+ #[lisp[
          (defprog bounded [burning before after]
            (if burning
                (if (= before 0) 0
                    (let [rest (- before 1)]
                      (let [left (half rest)]
                        (+ (tick) (+ (bounded True left 0)
                                     (bounded True (- rest left) 0))))))
                (let [work (fn [n] (bounded True n 0))]
                  (let [done (work before)]
                    (let [remaining (ask after)]
          ]lisp] tail ")))))")
          {"=" operator.eq "+" operator.add "-" operator.sub
           "half" (fn [n] (// n 2)) "tick" tick "via-host" via-host
           "ask" (fn [n] (Need "continue" n))}))
        (with [(.assertRaises self FuelExhausted)]
          (start program True 100000 0))
        (setv chunk (// (* 2 ticks) 3) ticks 0)
        (.assertGreater self chunk 0)

        ;; The tail alone fits. It must not fit after an equally large prefix.
        (setv control (start program False 0 chunk))
        (.assertIsInstance self control Suspension)
        (.assertEqual self (.resume control chunk) 0)
        (.assertEqual self ticks chunk)
        (setv ticks 0)
        (.clear host-events)
        (setv pending (start program False chunk chunk))
        (.assertIsInstance self pending Suspension)
        (assert-request self pending.request "continue" #(chunk))
        (.assertEqual self ticks chunk)
        (with [(.assertRaises self FuelExhausted)] (.resume pending chunk))
        (.assertGreater self ticks chunk)
        (.assertLess self ticks (* 2 chunk))
        (.assertEqual self host-events (if (= tail "(work remaining)") [] ["entered"]))
        (setv stopped-at ticks)
        (with [(.assertRaises self rejected)] (.resume pending chunk))
        (.assertEqual self ticks stopped-at)
        (.assertEqual self host-events (if (= tail "(work remaining)") [] ["entered"]))))))

(defclass LiveStoreTests [unittest.TestCase]
  (defn test_activated_skill_is_reused_in_process_and_after_store_reopen [self]
    (setv caps {"+" operator.add} events [])
    (defn developer [request]
      (assert-request self request "score" #(4))
      (.append events "develop")
      skill-source)
    (defn gate [revision]
      (setv value (revision 7))
      (.append events #("gate" value))
      (= value 107))
    (defn never-develop [request]
      (.fail self "An active skill must not call the developer."))
    (with [folder (TemporaryDirectory)]
      (setv path (str (/ (Path folder) "live.sqlite3")))
      (with [db (closing (open-store path))]
        (setv space (Space db caps) script (live-script events))
        (.authorize space "sim" "score" "held-out" gate)
        (.assertIsNone self (.active space "sim" "score"))
        (.assertEqual self (run-live script [4] space "sim" developer) 209)
        (.assertEqual self events [#("emit" "before") "develop" #("gate" 107)
                                   #("emit" 104) #("emit" 105)])
        (setv revision (.active space "sim" "score"))
        (.assertIsNotNone self revision)
        (setv ident revision.id)
        (.assertEqual self (revision 10) 110)
        (.clear events)
        (.assertEqual self (run-live script [8] space "sim" never-develop) 217)
        (.assertEqual self events [#("emit" "before") #("emit" 108) #("emit" 109)])
        (.assertEqual self (. (.active space "sim" "score") id) ident))
      (.clear events)
      ;; Policies are host state. The persisted route needs no new authorization.
      (with [db (closing (open-store path))]
        (setv fresh (Space db caps))
        (.assertEqual self (run-live (live-script events) [12] fresh "sim" never-develop) 225)
        (.assertEqual self events [#("emit" "before") #("emit" 112) #("emit" 113)])
        (.assertEqual self (. (.active fresh "sim" "score") id) ident))))

  (defn test_wrong_name_and_arity_are_rejected_before_activation [self]
    (for [[label candidate] [["name" "(defprog decoy [x] x)"]
                              ["arity" "(defprog score [x y] (+ x y))"]]]
      (with [_ (.subTest self :mismatch label) db (closing (open-store ":memory:"))]
        (setv events [] space (Space db {"+" operator.add}))
        (defn accept [revision]
          (.append events #("gate" revision.program))
          True)
        (defn developer [request]
          (assert-request self request "score" #(4))
          (.append events "develop")
          candidate)
        ;; Both routes have passing policies, so a missing policy cannot hide
        ;; a failure to validate the candidate before attempting activation.
        (.authorize space "sim" "score" "accept-score" accept)
        (.authorize space "sim" "decoy" "accept-decoy" accept)
        (with [(.assertRaises self rejected)]
          (run-live (live-script events) [4] space "sim" developer))
        (.assertEqual self events [#("emit" "before") "develop"])
        (.assertIsNone self (.active space "sim" "score"))
        (.assertIsNone self (.active space "sim" "decoy")))))

  (defn test_failed_evaluator_leaves_route_empty_without_replaying_effects [self]
    (with [db (closing (open-store ":memory:"))]
      (setv events [] space (Space db {"+" operator.add}))
      (defn developer [request]
        (assert-request self request "score" #(4))
        (.append events "develop")
        skill-source)
      (defn reject [revision]
        (.append events #("gate" (revision 7)))
        False)
      (.authorize space "sim" "score" "held-out" reject)
      (with [(.assertRaises self rejected)]
        (run-live (live-script events) [4] space "sim" developer))
      (.assertEqual self events [#("emit" "before") "develop" #("gate" 107)])
      (.assertIsNone self (.active space "sim" "score")))))
