"""An in-memory driver for checked programs, on the evaluator's owner thread."""

(import copy [deepcopy])
(import itertools [count])
(import prog_eval [Suspension start])
(import run_budget [UsageLedger active process-accounting time-limit])

(setv _ids (count 1))

(defclass _Process []
  (defn __init__ [self program]
    (setv self._id (str (next _ids))
          self._revision (getattr program "revision_id" (getattr program "id" None))
          self._budget (.get active)
          self._usage (UsageLedger)
          self._wait None
          self._evidence []))

  (defn [property] id [self] self._id))

(defn _publish [process state [wait None]]
  ;; Capture payloads now, before a later continuation can change them.
  (.append process._evidence (deepcopy state))
  (setv process._wait wait))

(defn _drive [process run #* args]
  (try
    (with [(process-accounting process._budget process._usage)]
      ;; Elapsed host waits count against the original deadline, not token usage.
      (time-limit)
      (setv outcome (run #* args)))
    (if (isinstance outcome Suspension)
      (do
        (setv need outcome.request
              ident (str (next _ids)))
        (_publish process
          {"status" "waiting"
           "request" {"id" ident "name" need.name "args" need.args}}
          #(ident outcome)))
      (_publish process {"status" "done" "result" outcome}))
    (except [error Exception]
      (_publish process {"status" "failed" "error" (str error)})))
  process)

(defn launch [program args]
  "Run a checked program until it waits, returns, or fails."
  (_drive (_Process program) (fn [] (start program #* args))))

(defn observe [process]
  "Return detached state and evidence, the shared allowance, and process-local usage."
  (setv view (deepcopy (dict (get process._evidence -1)
                            :id process.id :evidence process._evidence)))
  (.update view {"revision" process._revision
                 "budget" (when (is-not process._budget None) (.snapshot process._budget))
                 "usage" (.snapshot process._usage)})
  view)

(defn _claim [process request-id]
  (setv wait process._wait)
  (when (or (is wait None) (is-not (type request-id) str)
            (!= request-id (get wait 0)))
    (raise (ValueError "Request id does not match the current wait.")))
  ;; Retire the token before resuming any evaluator or host code.
  (setv process._wait None)
  (get wait 1))

(defn reply! [process request-id value]
  "Supply the named request's result and drive the same process onward."
  (setv pending (_claim process request-id))
  (_drive process pending.resume value))

(defn fail! [process request-id reason]
  "Retire the named wait without running its continuation."
  (_claim process request-id)
  (_publish process {"status" "failed" "error" (str reason)})
  process)
