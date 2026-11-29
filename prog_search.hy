"""Host capabilities for bounded, ordered program search.

Share one CallBudget across provider-facing branches (for inference.configure,
use the same object in each repository's :budget slot). Mapping itself does
not reserve calls.
"""

(import concurrent.futures [CancelledError ThreadPoolExecutor as_completed wait])
(import contextvars [copy_context])
(import threading [local])
(import inference [CallBudget])

(setv __all__ ["pmap" "attempt" "best" "top_k" "population_race" "CallBudget"])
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

(defn top-k [candidates score k]
  "Return up to k originals in descending score order, with stable ties.

  Score each input once, in input order. A score of None rejects the input.
  "
  (when (not (and (isinstance k int) (>= k 0)))
    (raise (ValueError "k must be a nonnegative integer.")))
  (setv ranked [])
  (for [candidate candidates]
    (setv rank (score candidate))
    (when (is-not rank None)
      (.append ranked [rank candidate])))
  (.sort ranked :key (fn [row] (get row 0)) :reverse True)
  (lfor [rank candidate] (cut ranked 0 k) candidate))

(defclass _RaceAllowanceExhausted [RuntimeError])

(defn population-race [incumbent pool policy first-tasks second-tasks fresh-tasks evaluate allowance]
  "Return a stored revision without changing deployment.

  The checked policy receives (pool first-score second-score select). Select is ordinary stable top-k.
  The policy chooses its shortlist using first-round scores, requests second
  scores for its survivors, and returns a one-element nomination or an empty list. A failed
  observation rejects the revision for that round, but does not skip its
  remaining observations. Scores are summed over each shared task set.

  The host supplies independent fresh observations and owns evaluate, which
  performs one skill call per invocation. Fresh tasks are not consumed until
  a valid nomination exists. Cancellation propagates; denial retains the incumbent.
  "
  ;; The store imports the evaluator, which imports these search helpers.
  (import prog_store [stored-revision?])
  (when (not (and (stored-revision? incumbent) (stored-revision? policy)))
    (raise (TypeError "The incumbent and policy must be stored revisions.")))
  (when (not (and (isinstance allowance int) (>= allowance 0)))
    (raise (ValueError "The call allowance must be a nonnegative integer.")))

  (defn distinct-stored [values [excluded []]]
    (setv seen (set excluded) revisions [])
    (for [rev values]
      (when (and (stored-revision? rev) (not-in rev.id seen))
        (.add seen rev.id)
        (.append revisions rev)))
    revisions)

  (setv remaining allowance second-ranks {})

  (defn observe [rev task]
    (nonlocal remaining)
    (when (= remaining 0)
      (raise (_RaceAllowanceExhausted)))
    (-= remaining 1)
    (get (attempt (fn [item] (evaluate rev item)) task) "result"))

  (defn numeric-score? [score]
    (or (isinstance score int)
        (and (isinstance score float) (< (float "-inf") score (float "inf")))))

  (defn round-scores [revisions tasks]
    (when (not revisions)
      (return {}))
    (setv totals (dfor rev revisions rev.id 0) observed False)
    (for [task tasks]
      (setv observed True)
      (for [rev revisions]
        (setv score (observe rev task) total (get totals rev.id)
              combined (if (and (is-not total None) (numeric-score? score))
                           (+ total score) None)
              (get totals rev.id) (if (numeric-score? combined) combined None))))
    (if observed totals {}))

  (defn first-score [rev]
    (when (stored-revision? rev) (.get first-ranks rev.id)))

  (defn second-score [rev]
    ;; Only the policy chooses survivors. Re-reading a score costs no calls.
    (when (is-not (first-score rev) None)
      (when (not-in rev.id second-ranks)
        (setv scores (round-scores [(get by-id rev.id)] shared-second)
              (get second-ranks rev.id) (.get scores rev.id)))
      (get second-ranks rev.id)))

  (try
    (setv candidates (distinct-stored pool [incumbent.id])
          by-id (dfor rev candidates rev.id rev)
          first-ranks (round-scores candidates first-tasks)
          shared-second (tuple second-tasks)
          nomination (get (attempt (fn [values] (policy values first-score second-score top-k))
                                   candidates) "result"))
    (when (not (and (isinstance nomination list) (= (len nomination) 1)
                    (stored-revision? (get nomination 0))
                    (is-not (.get second-ranks (. (get nomination 0) id)) None)))
      (return incumbent))
    (setv nominee (get nomination 0)
          challenger (get by-id nominee.id)
          confirmed (round-scores [incumbent challenger] fresh-tasks)
          current (.get confirmed incumbent.id)
          proposed (.get confirmed challenger.id))
    (if (and (is-not current None) (is-not proposed None) (> proposed current))
      challenger incumbent)
    (except [_RaceAllowanceExhausted] incumbent)))
