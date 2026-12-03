(import unittest)
(import pathlib [Path])
(import tempfile [TemporaryDirectory])
(import unittest.mock [patch])
(import audit [Journal inspect-call])
(import project_agent [ask])
(import subscription [SubscriptionTimeout])
(import run_budget [run-budget InsufficientTokens])

(defclass ResumeFrozenTurn [unittest.TestCase]
  (defn test-retry-uses-same-prompt-and-separate-audit-receipts [self]
    (with [tmp (TemporaryDirectory)]
      (setv db (/ (Path tmp) "calls.sqlite3")
            calls [] report {"requests" []})
      (defn responder [policy prompt]
        (.append calls [policy prompt])
        (cond
          (= (len calls) 1) {"fixture" True "source" "(context-read \"sources\" \"pin.hy\" 1 1)"}
          (= (len calls) 2) (raise (SubscriptionTimeout "transport timed out"))
          True {"fixture" True "source" "(done)"}))
      (with [steps (patch "project_agent.record_step" :wraps (getattr (__import__ "project_agent") "record_step"))]
        (.assertEqual self (ask {:report report :invoke (Journal responder db "subscription")}
          "edit" "Return (done)." {"sources" {"pin.hy" "pinned"}}) '(done))
        (.assertEqual self steps.call-count 2))
      (.assertEqual self (get calls 1) (get calls 2))
      (setv [_ failed retried] (get report "requests"))
      (.assertEqual self (get retried "retry_of") (get failed "activity_id"))
      (.assertEqual self (get (inspect-call db (get failed "activity_id")) "status") "failed")
      (.assertEqual self (get (inspect-call db (get retried "activity_id")) "status") "returned")))

  (defn test-retry-spends-fuel-and-stops-at-second-timeout [self]
    (for [[error ceiling expected calls] [[SubscriptionTimeout None RuntimeError 2]
                                         [SubscriptionTimeout 6000 InsufficientTokens 1]
                                         [RuntimeError None RuntimeError 1]]]
      (setv seen [])
      (defn fail [_ prompt] (.append seen prompt) (raise (error "stop")))
      (with [_ (run-budget ceiling 60) _ (.assertRaises self expected)]
        (ask {:invoke fail :report {"requests" []}} "plan" "Return (done)." {}))
      (.assertEqual self (len seen) calls))))
