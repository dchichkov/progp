(import json operator unittest)
(import contextlib [closing])
(import pathlib [Path])
(import tempfile [TemporaryDirectory])
(import prog_checkpoint [freeze thaw])
(import prog_eval [compile-prog read-prog start Need Suspension])
(import prog_store [Space])
(import releases [open-store])

(setv original "(defprog leaf [x] (let [opened (tick!)] (+ x (score x))))"
      replacement "(defprog leaf [x] 100)"
      middle "(defprog middle [x chosen] (+ 3 (chosen x)))"
      outer "(defprog outer [x chosen] (+ 5 (middle x chosen)))")

(defn root [deep]
  (setv invoke (compile-prog (read-prog middle) {"+" operator.add}))
  (if deep (compile-prog (read-prog outer) {"+" operator.add "middle" invoke}) invoke))

(defn verify [case deep]
  (setv log [] resolved []
        caps {"+" operator.add "tick!" (fn [] (.append log "opened") 1)
              "score" (fn [x] (Need "score" x))})
  (with [d (TemporaryDirectory)]
    (setv path (/ (Path d) "programs.sqlite3"))
    (with [db (closing (open-store path))]
      (setv space (Space db caps) old (.commit space original) pin old.id start-prog (root deep)
            pending (start start-prog 7 old))
      (.assertIsInstance case pending Suspension)
      (.assertEqual case log ["opened"])
      (try (setv wire (json.loads (json.dumps (freeze pending start-prog))))
        (except [err ValueError] (.fail case (+ "Cannot freeze the actual stored call at this depth: " (str err)))))
      (setv answer (pending.resume 4))
      (db.commit))
    (with [db (closing (open-store path))]
      (setv opened (Space db caps) next (.commit opened replacement))
      (.authorize opened "test" "leaf" "replacement-value" (fn [candidate] (= (candidate 7) 100)))
      (.activate opened "test" next None)
      (.assertEqual case ((.active opened "test" "leaf") 7) 100)
      (defn exact [ident] (.append resolved ident) (.load opened ident))
      (setv restored (thaw wire (root deep) :resolve-revision exact))
      (.assertEqual case restored.request.name "score")
      (.assertEqual case (list restored.request.args) [7])
      (.assertEqual case (restored.resume 4) answer)
      (.assertEqual case answer (if deep 19 14))
      (.assertEqual case (set resolved) #{pin})
      (with [_ (.assertRaises case ValueError)] (thaw wire (root deep) :resolve-revision (fn [_] next)))
      (.assertEqual case log ["opened"]))))

(defclass FixturePreflight [unittest.TestCase]
  (defn test_shallow_stored_call_on_real_store [self] (verify self False)))

(defclass DeepStoredCall [unittest.TestCase]
  (defn test_static_outer_and_exact_stored_inner [self] (verify self True)))
