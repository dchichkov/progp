"""Host capabilities for bounded, ordered program search.

Share one CallBudget across provider-facing branches (for inference.configure,
use the same object in each repository's :budget slot). Mapping itself does
not reserve calls.
"""

(import concurrent.futures [CancelledError ThreadPoolExecutor as_completed wait])
(import contextvars [copy_context])
(import threading [local])
(import inference [CallBudget])

(setv __all__ ["pmap" "attempt" "best" "CallBudget"])
(setv _worker (local))

(defn _mark-worker []
  (setv _worker.active True))

(setv _pool (ThreadPoolExecutor :max-workers 8 :initializer _mark-worker))

(defn pmap [work values]
  "Apply work concurrently, returning plain results in input order.

  Nested maps run inline so workers never wait for slots in their own pool.
  Every invocation, including an inline one, gets its own context copy.
  On failure, propagate the exception and cancel work not yet started.
  "
  (when (getattr _worker "active" False)
    (return (lfor value values (.run (copy_context) work value))))
  (setv positions {} results [])
  (try
    (for [value values]
      (setv context (copy_context)
            future (.submit _pool context.run work value)
            (get positions future) (len results))
      (.append results None))
    (for [future (as_completed positions)]
      (setv (get results (get positions future)) (.result future)))
    results
    (finally
      (for [future positions]
        (.cancel future))
      (wait positions))))

(defn attempt [work value]
  "Keep the input and either the result or an error message; propagate cancellation."
  (try
    {"value" value "result" (work value) "error" None}
    (except [CancelledError]
      (raise))
    (except [error Exception]
      {"value" value "result" None
       "error" (or (str error) (. (type error) __name__))})))

(defn best [candidates score]
  "Score each candidate once and return the original with the highest score.

  Return None from score to reject a candidate, including a failed attempt.
  Put the incumbent first to retain it on ties. Raise if none qualify.
  "
  (setv winner None winning-score None)
  (for [candidate candidates]
    (setv rank (score candidate))
    (when (and (is-not rank None)
               (or (is winning-score None) (> rank winning-score)))
      (setv winner candidate winning-score rank)))
  (when (is winning-score None)
    (raise (ValueError "No eligible search candidate.")))
  winner)
