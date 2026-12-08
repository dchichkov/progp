(import json operator unittest)
(import prog_eval [FuelExhausted Need Suspension compile-prog read-prog start])
(import prog_checkpoint [freeze thaw])

(setv rejected #(ValueError TypeError RuntimeError)
      source #[lisp[
(defprog app [x]
  (left x)
  (let [saved (+ x 10)
        n (right (+ 2 (need "score" x)))]
    (left (+ saved (right (+ n (+ (need "score" n) saved)))))))
]lisp])

(defn recorder [events label]
  (defn emit [value]
    (.append events #(label value))
    value)
  emit)

(defn checked [text events [fuel 1000]]
  (compile-prog (read-prog text)
    {"left" (recorder events "left") "right" (recorder events "right")
     "need" Need "+" operator.add "tick" events.append "opaque" (fn [] (object))} fuel))

(defn snapshot [waiting program]
  (json.loads (json.dumps (freeze waiting program))))

(defclass CheckpointTests [unittest.TestCase]
  (defn test_portable_root_requires_a_named_program [self]
    (setv make (checked "(defprog make [offset] (fn [x] (+ offset (need \"score\" x))))" [])
          closure (make 7)
          pending (start closure 3))
    (with [(.assertRaisesRegex self ValueError "compiled program")]
      (freeze pending closure)))

  (defn assert-need [self waiting arg]
    (.assertIsInstance self waiting Suspension)
    (.assertTrue self waiting.pending)
    (.assertIsInstance self waiting.request Need)
    (.assertEqual self waiting.request.name "score")
    (.assertEqual self (tuple waiting.request.args) #(arg)))

  (defn test_round_trip_twice_without_replay [self]
    (setv old [] middle [] final [] p (checked source old) waiting (start p 3))
    (self.assert-need waiting 3)
    (.assertEqual self old [#("left" 3)])
    (setv q (checked source middle) restored (thaw (snapshot waiting p) q))
    (self.assert-need restored 3)
    (.assertEqual self middle [])
    (setv again (.resume restored 5))
    (self.assert-need again 7)
    (.assertEqual self middle [#("right" 7)])
    (setv r (checked source final) last (thaw (snapshot again q) r))
    (self.assert-need last 7)
    (.assertEqual self final [])
    (.assertEqual self (.resume last 11) 44)
    (.assertEqual self final [#("right" 31) #("left" 44)])
    (.assertEqual self old [#("left" 3)])
    (.assertEqual self middle [#("right" 7)]))

  (defn test_checkpoint_reports_the_reached_need_site [self]
    (setv text #[lisp[(defprog app [flag]
      (if flag (need "score" 7) (need "score" (+ 3 4))))]lisp] sites [])
    (for [flag [True False True]]
      (setv p (checked text []) w (start p flag) payload (snapshot w p))
      (self.assert-need w 7)
      (setv req (.get payload "request" (.get payload "need" {}))
            site (or (.get payload "site") (.get payload "need_site")
                     (and (isinstance req dict) (.get req "site"))))
      (.assertIsInstance self site str)
      (.assertTrue self site)
      (.append sites site))
    (.assertNotEqual self (get sites 0) (get sites 1))
    (.assertEqual self (get sites 0) (get sites 2)))

  (defn test_rebinds_a_shared_list_and_refuses_an_incompatible_capability [self]
    (setv form (read-prog "(defprog app [a b] (need \"score\" a) (same a b))")
          caps {"need" Need "same" operator.is_ "threshold" 10}
          p (compile-prog form caps) shared [7]
          payload (snapshot (start p shared shared) p))
    (.assertIs self (.resume (thaw payload (compile-prog form caps)) 0) True)
    (with [(.assertRaises self ValueError)]
      (thaw payload (compile-prog form (| caps {"threshold" 11})))))

  (defn test_freeze_rejects_a_nested_call_without_spending_it [self]
    (setv p (checked "(defprog app [] ((fn [] (need \"score\" 5))))" [])
          pending (start p))
    (with [(.assertRaises self ValueError)] (freeze pending p))
    (.assertEqual self (.resume pending 7) 7))

  (defn test_fuel_exhausts_at_the_same_point [self]
    (setv ticks (lfor i (range 48) (.format " (tick {})" i))
          text (+ "(defprog app []" (.join "" (cut ticks 0 8))
                  " (need \"score\" 0)" (.join "" (cut ticks 8 None)) ")"))
    (for [fuel (range 61 65)]
      (with [(.subTest self :fuel fuel)]
        (setv a [] b [] p (checked text a fuel) original (start p)
              thawed (thaw (snapshot original p) (checked text b fuel)))
        (.assertEqual self a (list (range 8)))
        (.assertEqual self b [])
        (with [(.assertRaises self FuelExhausted)] (.resume original 0))
        (with [(.assertRaises self FuelExhausted)] (.resume thawed 0))
        (.assertTrue self (< 8 (len a) 48))
        (.assertEqual self b (cut a 8 None)))))

  (defn test_rejects_incompatible_checkpoints_and_host_values [self]
    (setv events [] p (checked source []) payload (snapshot (start p 3) p)
          bad (dict payload))
    (setv (get bad "version") -1)
    (with [(.assertRaises self rejected)] (thaw bad (checked source events)))
    (with [(.assertRaises self rejected)]
      (thaw payload (checked (.replace source "(+ x 10)" "(+ x 11)") events)))
    (setv p (checked "(defprog app [] (let [x (opaque)] (need \"score\" 0) (left x)))" events)
          waiting (start p))
    (self.assert-need waiting 0)
    (with [(.assertRaises self rejected)] (freeze waiting p))
    (.assertEqual self events [])))
