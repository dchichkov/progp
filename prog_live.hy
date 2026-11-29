"""Resolve checked program suspensions through one environment's active routes."""

(import prog_eval [Suspension _check-tree _signature read-form start])


(defn _check-arity [name params args]
  (setv expected (len params) actual (len args))
  (when (!= expected actual)
    (setv message "Program {} has arity {}, but the need has {} arguments.")
    (raise (ValueError (.format message name expected actual)))))


(defn resolve-need [pending space environment developer]
  "Resolve one suspension on the store's owner thread.

  Admission failures leave the continuation available for retry. Once the
  checked call is admitted, the original continuation is spent.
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
  (_check-arity name (if (is revision None) params revision.params) actuals)
  (when (is revision None)
    (setv candidate (space.commit form)
          ident (space.activate environment candidate None)
          revision (space.load ident)))
  (pending.call revision.runner #* actuals))


(defn run-live [program args space environment developer]
  "Run a checked program, resolving each suspension on the calling thread."
  (setv state (start program #* args))
  (while (isinstance state Suspension)
    (setv state (resolve-need state space environment developer)))
  state)
