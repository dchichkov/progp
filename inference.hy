(import time)
(import identity [current principal resident])
(import threading [Lock])
(import audit [model-call disposition])
(import programs [read-revision])

(setv standard {"model" "gpt-6.2-sol" "tier" "default" "effort" "low"
                "cache_key" "articoder-clamp-v1"})

(setv prices
  {#("gpt-6.2-sol" "default") [2.00 0.10 2.50 10.00]
   #("gpt-6-sol" "default")   [2.00 0.20 2.50 10.00]
   #("gpt-6-sol" "flex")      [1.00 0.10 1.25 5.00]})

(defn meter [call policy]
  (when (.get call "subscription") (return None))
  (setv usage (.get call "usage")
        tier (or (.get call "service_tier") (get policy "tier"))
        rates (.get prices #((get policy "model") tier)))
  (when (and usage rates (in "input_tokens" usage) (in "output_tokens" usage))
    (setv [ordinary read write output] rates
          details (or (.get usage "input_tokens_details") {})
          cached (.get details "cached_tokens" 0)
          written (.get details "cache_write_tokens" 0)
          inputs (get usage "input_tokens")
          outputs (get usage "output_tokens"))
    (return (/ (+ (* (- inputs cached written) ordinary) (* cached read)
                  (* written write) (* outputs output)) 1_000_000)))
  (when (.get call "fixture") (return 0.0)))

(defclass CallBudget []
  "A shared limit on provider attempts, including failures."
  (defn __init__ [self limit]
    (when (is-not (type limit) int)
      (raise (TypeError "Call budget limit must be an integer.")))
    (when (< limit 0)
      (raise (ValueError "Call budget limit must be nonnegative.")))
    (setv self._remaining limit self._lock (Lock))
    None)

  (defn remaining [self]
    (with [self._lock] self._remaining))

  (defn reserve [self]
    (with [self._lock]
      (when (= self._remaining 0)
        (raise (RuntimeError "Provider call budget exhausted.")))
      (-= self._remaining 1))
    None))

(defn configure [repo invoke policy]
  (when (getattr invoke "backend" None)
    (setv (get repo :principal) (principal (. (resident repo) address) invoke.backend)))
  (setv calls []
        (get repo :backend) (getattr invoke "backend" None)
        (get repo :policy) policy
        (get repo :calls) calls)
  (defn propose [prompt]
    (setv start (time.monotonic)
          request-policy (if (.pop repo ':read-document False) (dict policy :document_context True) policy)
          actor (. (or (.get current) (resident repo)) address)
          budget (.get repo ':budget))
    (when (is-not budget None) (.reserve budget))
    (setv call (model-call invoke request-policy prompt actor "repair")
          (get call "seconds") (- (time.monotonic) start)
          (get call "usd") (meter call policy))
    (.append calls call)
    (setv label (get repo :label)
          usage (or (.get call "usage") {})
          details (or (.get usage "input_tokens_details") {})
          actual (or (.get call "service_tier") "unreported")
          cost (get call "usd")
          estimate (if (is cost None) "unknown" f"${cost :.6f}")
          billing (if (.get call "subscription") "billing=ChatGPT plan" f"estimate={estimate}"))
    (print f"{label}{(get policy "model")} ({(get policy "effort")}) tier={(get policy "tier")}/{actual} input={(.get usage "input_tokens" "-")} cache-read={(.get details "cached_tokens" "-")} cache-write={(.get details "cache_write_tokens" "-")} output={(.get usage "output_tokens" "-")} {(get call "seconds") :.2f}s {billing}" :flush True)
    (when (in "error" call) (raise (RuntimeError (get call "error"))))
    (setv parsed (read-revision (get call "source") (get repo :goal :params)))
    (if (in :error parsed)
        (disposition invoke call "rejected" (get parsed :error))
        (disposition invoke call "parsed"))
    parsed)
  (setv (get repo :propose) propose)
  repo)
