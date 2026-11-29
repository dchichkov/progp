(import unittest)
(import inspect [signature])
(import unittest.mock [patch])
(import plan_submission [project-caps])
(import prog_eval [compile-prog read-prog])
(import run_budget [InsufficientTokens active run-budget])

(setv timed-retry "(with-budget 120 30 (fn [] (denied)) (fn [] (with-budget 40 (retry) (fn [] (work)))))"
      legacy-retry "(with-tokens 120 (fn [] (denied)) (fn [] (with-budget 40 (retry) (fn [] (work)))))"
      timed-error "(with-budget 40 12 (fn [] (work)) (fn [] (retry)))"
      legacy-error "(with-budget 40 12 (fn [] (work)))")

(defn exercise [case body * [delay 0] [body-error False] [timed-fallback False]]
  (setv caps (project-caps)
        timed (.get caps "with-budget")
        remaining (.get caps "remaining-tokens")
        events [] tick [100])
  (.assertTrue case (callable timed) "Checked plans must expose with-budget.")
  (.assertTrue case (callable remaining))

  (defn denied []
    (.fail case "The denied 120-token thunk must not run."))

  (defn retry []
    (.append events "retry")
    (.assertIs case (.get active) parent "The fallback must run in the original scope.")
    (.assertEqual case (remaining) 100 "Denial must leave the original tokens available.")
    (+= (get tick 0) delay)
    12)

  (defn work []
    (.append events "work")
    (setv child (.get active))
    (.assertIsNot case child parent)
    (.assertIs case child.parent parent)
    (.assertEqual case (remaining) 40)
    (.assertEqual case (.time-left child) (min 12 (- 60 delay)))
    (.reserve child 12)
    (.settle child 12 {"input_tokens" 5 "output_tokens" 2})
    (when body-error
      (.reserve child 41))
    "worked")

  (when timed-fallback
    (try
      (.bind (signature timed) 120 30 denied retry)
      (except [TypeError]
        (.fail case "with-budget must accept an optional zero-argument fallback after the thunk."))))

  (setv program (compile-prog (read-prog (+ "(defprog dispatch [] " body ")"))
                              (| caps {"denied" denied "retry" retry "work" work})))
  (with [_ (patch "run_budget.monotonic" :new (fn [] (get tick 0)))
         parent (run-budget 100 60)]
    (try
      (if body-error
        (with [_ (.assertRaisesRegex case InsufficientTokens "cannot reserve 41 tokens")]
          (program))
        (.assertEqual case (program) "worked"))
      (except [AssertionError] (raise))
      (except [error Exception]
        (.fail case (+ "Unexpected checked-plan exception: " (repr error)))))
    (.assertEqual case events (if body-error ["work"] ["retry" "work"]))
    (.assertIs case (.get active) parent)
    (.assertEqual case (.time-left parent) (- 60 delay))
    (.assertEqual case parent.held 0)
    (.assertEqual case parent.charged 7)
    (.assertEqual case (remaining) 93)))

(defclass FixturePreflight [unittest.TestCase]
  (defn test-legacy-budget-calls [self]
    (exercise self legacy-retry :delay 8)
    (exercise self legacy-error :body-error True)))

(defclass NativeCheckedBudgetFallback [unittest.TestCase]
  (defn test-denied-timed-allocation-can-retry [self]
    (for [delay [8 55]]
      (with [_ (.subTest self :delay delay)]
        (exercise self timed-retry :delay delay :timed-fallback True))))

  (defn test-admitted-error-propagates-without-fallback [self]
    (exercise self timed-error :body-error True :timed-fallback True)))
