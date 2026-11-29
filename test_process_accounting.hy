(import unittest)
(import audit [model-call])
(import coder_context [estimate])
(import prog_eval [Need compile-prog read-prog])
(import run_budget [active run-budget])
(import test_proc [proc-api request-id snapshot])

(defclass ProcessAccountingTests [unittest.TestCase]
  (defn test_resumed_call_charges_launch_budget_without_claiming_sibling_usage [self]
    (setv [launch observe reply! fail!] (proc-api self)
          policy {"output_limit" 5}
          actual {"input_tokens" 4 "cached_input_tokens" 2 "output_tokens" 2}
          estimated (+ (estimate (len (.encode "abc"))) (get policy "output_limit")))
    (defn provider [_ prompt]
      (if (= prompt "abc")
        {"source" "finished"}
        {"source" "ready" "usage" actual}))
    (defn infer [prompt stage]
      (get (model-call provider policy prompt "process-test" stage) "source"))
    (setv program (compile-prog
      (read-prog "(defprog script [] (let [text (infer \"start\" \"plan\") answer (need \"host\" text)] (infer answer \"edit\")))")
      {"infer" infer "need" Need}))
    (with [origin (run-budget 100 None)]
      (setv process (launch program [])
            waiting (snapshot self observe process "waiting")
            pending (request-id self waiting "host" #("ready")))
      (self.assertEqual (get (.snapshot origin) "tokens-charged") 6)
      (snapshot self observe (launch program []) "waiting")
      (self.assertEqual (get (.snapshot origin) "tokens-charged") 12))
    (with [ambient (run-budget 200 None)]
      (self.assertIs (reply! process pending "abc") process)
      (self.assertEqual (get (.snapshot origin) "tokens-charged") (+ 12 estimated)
        "The resumed request must settle against the allowance captured at launch")
      (self.assertEqual (get (.snapshot ambient) "tokens-charged") 0)
      (self.assertIs (.get active) ambient))
    (setv done (snapshot self observe process "done"))
    (self.assertEqual (.get done "result") "finished")
    (self.assertIn "budget" done)
    (self.assertEqual (get done "budget") (.snapshot origin))
    (self.assertIn "usage" done)
    (setv usage (get done "usage"))
    (self.assertIsInstance usage dict)
    (self.assertIn "plan" usage)
    (self.assertIn "edit" usage)
    (for [[key value] (.items actual)]
      (self.assertEqual (.get (get usage "plan") key) value)
      (self.assertEqual (.get (get usage "edit") key 0) 0))
    (self.assertEqual (.get (get usage "plan") "estimated_tokens" 0) 0)
    (self.assertEqual (.get (get usage "edit") "estimated_tokens") estimated)))
