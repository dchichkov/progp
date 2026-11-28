(import unittest inference)
(import audit [Journal inspect-call])
(import contextlib [closing])
(import parallel [fork median-goal parallel-map workers])
(import pathlib [Path])
(import programs [repository clamp-goal evaluate])
(import tempfile [TemporaryDirectory])
(import threading [Barrier Lock])

(defclass ProviderCallBudgetTests [unittest.TestCase]
  (defn budget-type [self]
    (setv factory (getattr inference "CallBudget" None))
    (.assertTrue self (callable factory) "inference.CallBudget(limit) must exist")
    factory)

  (defn test_concurrent_forks_share_two_calls_even_when_one_raises [self]
    (setv budget ((.budget-type self) 2)
          started (Barrier 3) lock (Lock) prompts []
          usage {"input_tokens" 1234 "output_tokens" 37}
          source "(max (min left middle) (min (max left middle) right))")
    (defn invoke [policy prompt]
      (with [lock]
        (.append prompts prompt)
        (setv ordinal (len prompts)))
      (when (= ordinal 1) (raise (RuntimeError "offline provider failed")))
      {"source" source "usage" usage "fixture" True})
    (defn propose-once [branch]
      (.wait started :timeout 5)
      (setv (get branch :proposal) ((get branch :propose) (. (get branch :principal) address)))
      branch)
    (with [directory (TemporaryDirectory)]
      (setv path (/ (Path directory) "activity.sqlite3")
            journal (Journal invoke path "fixture")
            repo (repository None median-goal)
            (get repo :budget) budget
            (get repo :workers) workers
            (get repo :invoke) journal
            branches (fork repo 3))
      (for [branch branches]
        (.assertIn self ':budget branch)
        (.assertIs self (get branch :budget) budget))
      (setv results (parallel-map propose-once branches))
      (.assertEqual self (len prompts) 2)
      (.assertEqual self (len (set prompts)) 2)
      (setv by-actor (dfor branch results (. (get branch :principal) address) branch)
            failed (get by-actor (get prompts 0))
            admitted (get by-actor (get prompts 1))
            denied (get by-actor (next (iter (- (set by-actor) (set prompts))))))
      (.assertIn self ':error failed)
      (.assertIn self "offline provider failed" (get failed :error))
      (.assertIn self ':error denied)
      (.assertEqual self (get denied :calls) [])
      (.assertIn self ':proposal admitted)
      (.assertEqual self (evaluate (get admitted :proposal) median-goal) [])
      (.assertEqual self (len (get admitted :calls)) 1)
      (setv receipt (get admitted :calls 0))
      (.assertIn self "activity_id" receipt)
      (.assertEqual self (.get receipt "usage") usage)
      (.assertEqual self (.get receipt "source") source)
      (with [( .assertRaises self RuntimeError)]
        ((get admitted :propose) "retry after exhaustion"))
      (.assertEqual self (len prompts) 2)
      (with [db (closing (.connect journal))]
        (setv rows (.fetchall (.execute db "SELECT actor, stage, status FROM calls"))))
      (.assertCountEqual self rows [#((get prompts 0) "repair" "failed") #((get prompts 1) "repair" "returned")])
      (setv recorded (inspect-call path (get receipt "activity_id")))
      (.assertIsNotNone self recorded)
      (.assertEqual self (get recorded "actor") (get prompts 1))
      (.assertEqual self (get recorded "decision") "parsed")
      (.assertEqual self (get recorded "response" "usage") usage)))

  (defn test_limit_validation_zero_and_unbudgeted_serial [self]
    (setv make-budget (.budget-type self) prompts [])
    (for [limit [-1 1.5 2.0 "2" None True]]
      (with [(.subTest self :limit limit)]
        (with [(.assertRaises self #(TypeError ValueError))]
          (make-budget limit))))
    (defn invoke [policy prompt]
      (.append prompts prompt)
      {"source" "(min upper (max lower value))" "fixture" True})
    (setv blocked (repository None clamp-goal)
          (get blocked :budget) (make-budget 0))
    (inference.configure blocked invoke inference.standard)
    (with [(.assertRaises self RuntimeError)]
      ((get blocked :propose) "zero-budget repair"))
    (.assertEqual self prompts [])
    (setv serial (inference.configure (repository None clamp-goal) invoke inference.standard))
    (for [prompt ["first repair" "second repair" "third repair"]]
      (.assertEqual self (evaluate ((get serial :propose) prompt) clamp-goal) []))
    (.assertEqual self prompts ["first repair" "second repair" "third repair"])
    (.assertEqual self (len (get serial :calls)) 3)))

(when (= __name__ "__main__") (unittest.main))
