(import io json unittest)
(import contextlib [nullcontext])
(import threading [Barrier])
(import types [SimpleNamespace])
(import unittest.mock [Mock patch])
(import audit [model-call])
(import coder_context [context])
(import prog_search [pmap])
(import project_agent [ProjectContextError context-profile default-context-tokens prepare-context])
(import run_budget [run-budget time-limit])
(import runtime [sol-client])
(import subscription [subscription-client])
(import work [budget-summary])

(defclass RunBudgetTests [unittest.TestCase]
  (defn test-parallel-workers-share-one-reservation [self]
    (setv start (Barrier 2) finish (Barrier 2)
          policy {"output_limit" 10})
    (defn backend [_ prompt]
      ;; Release the successful worker only after the competitor has tried to reserve.
      (.wait finish 5)
      {"usage" {"input_tokens" 3 "cached_input_tokens" 2 "output_tokens" 1}})
    (defn worker [_]
      (.wait start 5)
      (try (model-call backend policy "abc" "worker" "edit")
           (except [error ValueError]
             (self.assertIn "Run token budget" (str error))
             (.wait finish 5)
             None)))
    (with [budget (run-budget 11 None)]
      (setv replies (pmap worker [1 2]))
      (self.assertEqual (len (list (filter bool replies))) 1)
      (self.assertEqual (budget-summary {}) {"run-tokens" 11 "tokens-charged" 4 "tokens-reserved" 0 "tokens-left" 7})))

  (defn test-failed-unmetered-request-retains-estimate [self]
    (setv backend (Mock :spec (fn [policy prompt] None) :side_effect (RuntimeError "connection closed")))
    (with [budget (run-budget 6 None)]
      (with [(self.assertRaisesRegex RuntimeError "connection")]
        (model-call backend {"output_limit" 5} "abc" "coder" "plan"))
      (with [(self.assertRaisesRegex ValueError "Run token budget")]
        (model-call backend {"output_limit" 5} "abc" "coder" "plan"))
      (self.assertEqual (get (.snapshot budget) "tokens-charged") 6)
      (self.assertEqual backend.call_count 1)))

  (defn test-deadline-is-shared-by-waits-and-provider-admission [self]
    (setv backend (Mock))
    (with [clock (patch "run_budget.monotonic" :return_value 100)
           budget (run-budget None 3)]
      (setv clock.return-value 101)
      (self.assertEqual (time-limit 90) 2)
      (self.assertEqual (time-limit 1) 1)
      (setv clock.return-value 103)
      (with [(self.assertRaisesRegex ValueError "wall-clock")]
        (model-call backend {} "" "coder" "review"))
      (backend.assert_not_called)
      (self.assertEqual (get (.snapshot budget) "seconds-left") 0)))

  (defn test-hard-context-boundary-includes-reserved-output [self]
    (self.assertEqual default-context-tokens 131072)
    (setv run {:invoke (fn [_ p] (self.fail "Boundary check should run locally"))
               :confirm-tokens (+ default-context-tokens 1)}
          view (fn [n] (context "lisp" "reply" {"payload" (* "x" n)}))
          info (context-profile run (view 0))
          size (- (* 3 (- default-context-tokens (get info "output_reserve"))) (get info "bytes"))
          [v near] (prepare-context run "edit" (view size)))
    (self.assertEqual (+ (get near "estimated_input_tokens") (get near "output_reserve")) default-context-tokens)
    (with [(self.assertRaisesRegex ProjectContextError "131072 tokens")]
      (prepare-context run "edit" (view (+ size 1)))))

  (defn test-both-project-transports-forward-the-complete-prompt [self]
    (setv prompt (* "é" 54000)
          policy {"model" "test" "effort" "high" "tier" "default" "cache_key" "test" "document_context" True}
          response {"status" "completed" "output" [{"type" "message" "content" [{"type" "output_text" "text" "(done)"}]}]}
          login (SimpleNamespace :returncode 0 :stdout "Logged in using ChatGPT" :stderr "")
          turn (SimpleNamespace :returncode 0 :stderr "" :stdout (.join "\n" (map json.dumps
                [{"type" "item.completed" "item" {"type" "agent_message" "text" "(done)"}}
                 {"type" "turn.completed"}]))))
    (with [post (patch "runtime.urlopen" :return_value (nullcontext (io.StringIO (json.dumps response))))]
      (self.assertEqual (get ((sol-client "test" :prompt-limit None) policy prompt) "source") "(done)")
      (self.assertEqual (get (json.loads (. (get post.call-args.args 0) data)) "input") prompt)
      (with [(self.assertRaisesRegex RuntimeError "byte limit")]
        ((sol-client "test") policy prompt))
      (post.assert_called_once))
    (with [run (patch "subscription.subprocess.run" :side_effect [login turn login])]
      (self.assertEqual (get ((subscription-client :prompt-limit None) policy prompt) "source") "(done)")
      (self.assertEqual (get run.call-args.kwargs "input") prompt)
      (with [(self.assertRaisesRegex RuntimeError "byte limit")]
        ((subscription-client) policy prompt))
      (self.assertEqual run.call_count 3))))
