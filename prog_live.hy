"""Resolve checked program suspensions through one environment's active routes."""

(import prog_eval [FuelExhausted RepairNeed Suspension _check-tree _signature read-form start])


(defn repairable [name step condition]
  "Wrap a synchronous step as a repair point. Only use for steps safe to repeat."
  (fn [#* args]
    (try
      (step #* args)
      (except [FuelExhausted] (raise))
      (except [error condition]
        (RepairNeed name (.format "{}: {}" (getattr (type error) "__name__") (str error)) #* args)))))


(defn _check-arity [name params args]
  (setv expected (len params) actual (len args))
  (when (!= expected actual)
    (setv message "Program {} has arity {}, but the need has {} arguments.")
    (raise (ValueError (.format message name expected actual)))))


(defn resolve-need [pending space environment developer [on-candidate None] [on-ready None]]
  "Resolve one suspension on the store's owner thread.

  On-candidate receives a pinned revision and its admission evidence, including
  failures. On-ready runs only after successful admission and evidence recording,
  immediately before the continuation is consumed. Admission failures leave the
  continuation available for retry.
  "
  (when (not (isinstance pending Suspension))
    (raise (TypeError "resolve-need expects a suspension.")))
  (pending._continuation)
  (setv need pending.request
        name need.name
        actuals (tuple need.args)
        revision (space.active environment name))
  (when (is revision None)
    (setv form (developer need))
    (if (isinstance form str)
      (setv form (read-form form))
      (_check-tree form))
    (setv [proposed-name params _] (_signature form))
    (when (!= proposed-name name)
      (raise (ValueError (.format "Expected program {}, got {}." name proposed-name)))))
  (setv candidate revision
        source (if (is revision None) "candidate" "active")
        check "arity")
  (try
    (_check-arity name (if (is revision None) params revision.params) actuals)
    (when (is revision None)
      (setv candidate (space.commit form)
            check "activation"
            ident (space.activate environment candidate None)
            check "load"
            revision (space.load ident)))
    (except [error Exception]
      (when (and (is-not candidate None) (is-not on-candidate None))
        (on-candidate candidate {"source" source "status" "rejected"
                                 "check" check "failure" (str error)}))
      (raise)))
  (when (is-not on-candidate None)
    (on-candidate revision {"source" source "status" "selected"
                            "check" (if (= source "active") "arity" "activation")
                            "failure" None}))
  (when (is-not on-ready None) (on-ready))
  (pending.call revision #* actuals))


(defn drive-requests [state [on-request None]]
  "Drive a checked result or suspension through its remaining live requests."
  (while (isinstance state Suspension)
    (when (is on-request None)
      (raise (RuntimeError f"No handler for checked request: {state.request.name}.")))
    (setv pending state)
    (when (not pending.pending)
      (raise (RuntimeError "Handler returned a consumed suspension.")))
    (setv state (on-request pending))
    (when pending.pending
      (raise (RuntimeError "Handler returned without consuming the continuation."))))
  state)


(defn run-requests [program args [on-request None]]
  "Run a checked program and handle each live suspension outside the evaluator."
  (drive-requests (start program #* args) on-request))


(defn live-handler [space environment developer [on-break None]]
  "Build a suspension handler for this thread's live routes."
  (fn [pending]
    (setv hooks (when (is-not on-break None) (on-break pending)))
    (resolve-need pending space environment developer #* (or hooks #()))))

(defn run-live [program args space environment developer [on-break None]]
  "Run a checked program, resolving suspensions on the calling thread.

  On-break receives each suspension before admission. It may return a pair
  of per-suspension callbacks (on-candidate, on-ready), or None.
  "
  (run-requests program args (live-handler space environment developer on-break)))
