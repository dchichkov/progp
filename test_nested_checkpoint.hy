(import json operator unittest)
(import prog_checkpoint [freeze thaw])
(import prog_eval [FuelExhausted Need Suspension compile-prog read-prog start])

(setv caller-source "(defprog app [] (let [n (tick!)] (+ n (helper 7))))"
      helper-source #[lisp[(defprog helper [x] (+ (+ x 1) (ask "score" x)))]lisp]
      changed-helper-source #[lisp[(defprog helper [x] (+ (+ x 2) (ask "score" x)))]lisp])

(defn checked [events [source helper-source] [answer None] [fuel 1000]]
  (defn tick []
    (.append events "tick")
    11)
  (defn ask [name x]
    (.append events #(name x))
    (if (is answer None) (Need name x) answer))
  (setv helper (compile-prog (read-prog source) {"+" operator.add "ask" ask} fuel))
  (compile-prog (read-prog caller-source)
    {"+" operator.add "tick!" tick "helper" helper} fuel))

(defclass NestedCheckpointTests [unittest.TestCase]
  (defn checkpoint [self waiting program]
    (try
      (json.loads (json.dumps (freeze waiting program)))
      (except [exc [ValueError TypeError RuntimeError]]
        (.fail self (+ "Could not checkpoint the statically bound helper: " (str exc))))))

  (defn assert-score-request [self waiting]
    (.assertIsInstance self waiting Suspension)
    (.assertTrue self waiting.pending)
    (.assertIsInstance self waiting.request Need)
    (.assertEqual self waiting.request.name "score")
    (.assertEqual self (tuple waiting.request.args) #(7)))

  (defn test_nested_checkpoint_resumes_both_frames_without_replaying_effects [self]
    (setv baseline-effects [] original-effects [] resumed-effects [] changed-effects []
          expected (start (checked baseline-effects :answer 8))
          original (checked original-effects)
          waiting (start original))
    (.assertEqual self expected 27)
    (.assertEqual self baseline-effects ["tick" #("score" 7)])
    (.assert-score-request self waiting)
    (.assertEqual self original-effects baseline-effects)
    (setv wire (.checkpoint self waiting original)
          matching (checked resumed-effects)
          changed (checked changed-effects changed-helper-source))
    (with [(.assertRaises self #(ValueError TypeError RuntimeError))]
      (thaw wire changed))
    (.assertEqual self changed-effects [])
    (setv restored (thaw wire matching))
    (.assert-score-request self restored)
    (.assertEqual self resumed-effects [])
    (.assertEqual self (.resume restored 8) expected)
    (.assertEqual self resumed-effects [])
    (.assertEqual self original-effects baseline-effects))

  (defn test_nested_checkpoint_does_not_refill_shared_fuel [self]
    ;; Find the first budget that reaches the request without depending on bytecode size.
    (setv waiting None)
    (for [fuel (range 1 128)]
      (setv original (checked [] :fuel fuel))
      (try
        (setv waiting (start original))
        (except [FuelExhausted] (continue)))
      (break))
    (.assert-score-request self waiting)
    (setv reference (start (checked [] :fuel fuel)))
    (.assert-score-request self reference)
    (.assertRaises self FuelExhausted reference.resume 8)
    (setv effects []
          restored (thaw (.checkpoint self waiting original) (checked effects :fuel fuel)))
    (.assert-score-request self restored)
    (.assertRaises self FuelExhausted restored.resume 8)
    (.assertEqual self effects [])))
