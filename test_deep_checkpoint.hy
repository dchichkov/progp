(import json operator os subprocess sys tempfile unittest)
(import prog_eval)
(import prog_eval [FuelExhausted Need Suspension compile-prog read-prog start])
(import prog_checkpoint [freeze thaw])

(defn checked [effects deep fuel [changed False]]
  (defn tick []
    (.append effects "tick")
    11)
  (defn ask [name x]
    (.append effects [name x])
    (Need name x))
  (defn finish [value]
    (.append effects "finish")
    value)
  (setv leaf (compile-prog
    (read-prog (if (and changed (not deep))
      "(defprog leaf [x] (+ (+ x 2) (ask \"score\" x)))"
      "(defprog leaf [x] (+ (+ x 1) (ask \"score\" x)))"))
    {"+" operator.add "ask" ask} fuel)
    entry (if deep "middle" "leaf")
    callee (if deep
      (compile-prog (read-prog (if changed
        "(defprog middle [y] (let [bias (+ y 101)] (+ (* 2 (leaf y)) bias)))"
        "(defprog middle [y] (let [bias (+ y 100)] (+ (* 2 (leaf y)) bias)))"))
        {"+" operator.add "*" operator.mul "leaf" leaf} fuel)
      leaf))
  (compile-prog (read-prog (+ "(defprog app [] (let [n (tick!)] (let [value (+ n ("
    entry " 7))] (finish! value))))"))
    {"+" operator.add "tick!" tick "finish!" finish entry callee} fuel))

(defn least-finishing-fuel [self deep expected]
  (for [fuel (range 1 128)]
    (try
      (setv waiting (start (checked [] deep fuel)))
      (.assertIsInstance self waiting Suspension)
      (.assertEqual self (.resume waiting 8) expected)
      (return fuel)
      (except [FuelExhausted] None)))
  (.fail self "The in-memory fixture never finished within 127 fuel."))

(defn resume-report [waiting effects]
  (setv request [waiting.request.name (list waiting.request.args)]
        pending waiting.pending
        result (try ["returned" (.resume waiting 8)]
                 (except [FuelExhausted] ["fuel-exhausted"])))
  {"pending" pending "request" request "result" result "effects" effects})

(defn checkpoint-case [self deep fuel]
  (setv effects []
        program (checked effects deep fuel)
        waiting (start program))
  (.assertIsInstance self waiting Suspension)
  (.assertIsInstance self waiting.request Need)
  (.assertTrue self waiting.pending)
  (.assertEqual self waiting.request.name "score")
  (.assertEqual self (list waiting.request.args) [7])
  (setv wire (try (freeze waiting program)
               (except [exc [ValueError TypeError RuntimeError]]
                 (.fail self (+ "Could not freeze the pending score request: " (str exc))))))
  (.assertEqual self effects ["tick" ["score" 7]])
  (.clear effects)
  #(wire (resume-report waiting effects)))

(defn restore-cli [path depth]
  (setv deep (= depth "deep"))
  (with [source (open path :encoding "utf-8")]
    (setv bundle (json.load source)))
  (setv fuel (get bundle "fuel")
        changed-effects []
        changed (checked changed-effects deep fuel :changed True)
        rejected (try
                   (do (thaw (get bundle "normal") changed) False)
                   (except [[ValueError TypeError RuntimeError]] True))
        report {"rejected" rejected "changed_effects" changed-effects})
  (for [[label budget] [["normal" fuel] ["tight" (- fuel 1)]]]
    (setv effects []
          waiting (thaw (get bundle label) (checked effects deep budget))
          (get report label) (resume-report waiting effects)))
  (print (json.dumps report)))

(defn check-round-trip [self deep expected]
  ;; Use adjacent budgets on opposite sides of the in-memory completion boundary.
  (setv fuel (least-finishing-fuel self deep expected)
        [normal-wire normal] (checkpoint-case self deep fuel)
        [tight-wire tight] (checkpoint-case self deep (- fuel 1)))
  (.assertEqual self normal {"pending" True "request" ["score" [7]]
    "result" ["returned" expected] "effects" ["finish"]})
  (.assertEqual self (get tight "result") ["fuel-exhausted"])
  ;; The Hy CLI can set sys.executable to hy/__main__.py rather than Python.
  ;; Launch Python from the current environment so the child has the same Hy.
  (setv python (if (= os.name "nt")
    (os.path.join sys.prefix (if (!= sys.prefix sys.base_prefix) "Scripts" "") "python.exe")
    (os.path.join sys.prefix "bin" "python3")))
  (with [directory (tempfile.TemporaryDirectory)]
    (setv path (os.path.join directory "pending.json"))
    (with [out (open path "w" :encoding "utf-8")]
      (json.dump {"fuel" fuel "normal" normal-wire "tight" tight-wire} out))
    (setv child (try
      (subprocess.run [python "-B" "-c"
        "import sys, hy; sys.path.insert(0, sys.argv[1]); from test_deep_checkpoint import restore_cli; restore_cli(sys.argv[2], sys.argv[3])"
        (os.path.dirname (os.path.abspath __file__)) path (if deep "deep" "shallow")]
        :cwd (os.path.dirname (os.path.abspath prog_eval.__file__))
        :capture_output True :text True :timeout 20)
      (except [exc [OSError subprocess.TimeoutExpired]]
        (.fail self (+ "Could not run checkpoint restoration in fresh Python: " (str exc)))))))
  (.assertEqual self child.returncode 0 (+ child.stdout child.stderr))
  (setv restored (try (json.loads child.stdout)
    (except [json.JSONDecodeError] (.fail self (+ "Expected a JSON recovery report: " child.stdout)))))
  (.assertEqual self restored {"rejected" True "changed_effects" [] "normal" normal "tight" tight}))

(defclass FixturePreflight [unittest.TestCase]
  (defn test_existing_checkpoint_and_deep_in_memory_contracts [self]
    (check-round-trip self False 27)
    (least-finishing-fuel self True 150)))

(defclass DeepCheckpointTests [unittest.TestCase]
  (defn test_two_checked_callers_recover_in_a_fresh_interpreter [self]
    (check-round-trip self True 150)))
