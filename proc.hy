"""An in-memory driver for checked programs, on the evaluator's owner thread."""

(import prog_checkpoint)
(import collections.abc [Mapping])
(import copy [deepcopy])
(import prog_store [stored-revision?])
(import itertools [count])
(import threading [current-thread])
(import prog_eval [AuthorizationNeed Need RepairNeed Suspension _Closure
                   _start-process _with-process-driver])
(import prog_store [Revision])
(import run_budget [UsageLedger active process-accounting time-limit])

(setv _ids (count 1))

(defclass _Process []
  (defn __init__ [self program services]
    (when (and (is-not services None) (not (isinstance services Mapping)))
      (raise (ValueError "Expected a mapping of service names to revisions or checked closures.")))
    (setv self._id (str (next _ids)) self._services {})
    (for [[name target] (.items (if (is services None) {} (dict services)))]
      (when (not (and (is (type name) str) name))
        (raise (ValueError "Expected a nonempty service name.")))
      (setv service-id (cond
        (stored-revision? target) target.id
        (is (type target) _Closure) (.format "closure:{}:{}" self._id name)
        True (raise (ValueError "Expected a stored revision handle or checked closure."))))
      (setv (get self._services name) #(service-id target)))
    (setv self._owner (current-thread)
          self._revision (getattr program "revision_id" (getattr program "id" None))
          self._budget (.get active)
          self._usage (UsageLedger)
          self._wait None
          self._forwarded-by None
          self._handling False
          self._result None
          self._evidence []))

  (defn [property] id [self] self._id))

(setv _scalar-types #(#(str str.__str__) #(bytes bytes.__bytes__)
                     #(int int.__int__) #(float float.__float__)
                     #(complex complex.__complex__)))

(defn _evidence-copy [value]
  "Detach plain lists, tuples and dicts; normalize scalar subclasses.

  Handles become (tag, id) pairs. Other values become ('opaque',).
  Dict keys are projected too, so equal projected keys coalesce."
  (setv memo {} seen (set))
  (defn visit [item]
    (setv ident (id item) kind (type item))
    (when (in ident seen) (return))
    (.add seen ident)
    (cond
      (is kind Revision) (setv (get memo ident) #("revision" item.id))
      (is kind _Process) (setv (get memo ident) #("process" item.id))
      (is kind dict) (for [[key child] (.items item)] (visit key) (visit child))
      (or (is kind list) (is kind tuple)) (for [child item] (visit child))
      (or (is item None) (is kind bool)) None
      True (do
        (for [[base normalize] _scalar-types]
          (when (is kind base) (return))
          (when (issubclass kind base)
            (setv (get memo ident) (normalize item))
            (return)))
        (setv (get memo ident) #("opaque")))))
  ;; Seed deepcopy before it sees any non-data leaves; it handles data cycles and aliases.
  (visit value)
  (deepcopy value memo))

(defn _publish [process state [wait None]]
  ;; Capture evidence now, without replacing the value a consumer will receive.
  (setv snapshot (_evidence-copy state)
        previous (when (is-not process._wait None) (get process._wait 1))
        pending (when (is-not wait None) (get wait 1)))
  ;; Claim or transfer the child wait before retiring the old forwarding token.
  (when (isinstance pending _ForwardedWait)
    (_lookup-wait pending._child pending._ident
      (when (and (isinstance previous _ForwardedWait)
                 (is previous._child pending._child))
        previous))
    (setv pending._child._forwarded-by pending))
  (when (and (isinstance previous _ForwardedWait)
             (is previous._child._forwarded-by previous))
    (setv previous._child._forwarded-by None))
  (setv process._result (.get state "result")
        process._wait wait)
  (.append process._evidence snapshot))

(defclass _AwaitNeed [Need]
  (defn __init__ [self child finish]
    (.__init__ (super) "await-result")
    (setv self.child child self.finish finish)))

(defclass _ForwardedWait [Suspension]
  "Expose one child request while retaining the waiting parent continuation."
  (defn __init__ [self parent awaiting]
    (setv child awaiting.child
          [ident pending] child._wait
          self._parent parent self._child child self._awaiting awaiting
          self._ident ident self._pending-child pending
          self.request pending.request self._callee pending._callee))

  (defn [property] pending [self]
    self._pending-child.pending)

  (defn _discard [self]
    ;; Discard only the parent continuation; publishing releases the child wait.
    (self._parent._discard))

  (defn _continuation [self]
    (self._parent._continuation)
    (._continuation (_lookup-wait self._child self._ident self)))

  (defn _advance [self handler]
    (setv child (_handle-wait self._child self._ident handler self))
    (if (is child._wait None)
      (self._parent.resume (self._awaiting.finish child))
      (_ForwardedWait self._parent self._awaiting)))

  (defn resume [self value]
    (self._advance (fn [wait] (wait.resume value))))

  (defn call [self closure #* args]
    (self._advance (fn [wait] (wait.call closure #* args)))))

(defn _request-service [issuer pending]
  ;; Resolve the captured origin; handle! still validates the live wait chain.
  (while (isinstance pending _ForwardedWait)
    (setv issuer pending._child
          pending pending._pending-child))
  (setv name pending.request.name)
  (if (isinstance name str)
    (.get issuer._services (str.__str__ name) #(None None))
    #(None None)))

(defn _drive [process run [pending None]]
  (try
    (with [(process-accounting process._budget process._usage)]
      (time-limit)
      (setv outcome (run)))
    (when (and (is-not pending None) pending.pending)
      (raise (RuntimeError "Handler returned without consuming the continuation.")))
    (if (isinstance outcome Suspension)
      (do
        (when (isinstance outcome.request _AwaitNeed)
          (setv outcome (_ForwardedWait outcome outcome.request)))
        (setv need outcome.request
              ident (str (next _ids))
              request {"id" ident "name" need.name "args" need.args})
        (when (isinstance need RepairNeed)
          (setv (get request "failure") need.failure))
        (when (isinstance need AuthorizationNeed)
          (setv (get request "authorization") need.authorization))
        (when (isinstance outcome _ForwardedWait)
          (setv [service-id _] (_request-service process outcome))
          (when (is-not service-id None)
            (setv (get request "service-id") service-id)))
        (_publish process {"status" "waiting" "request" request} #(ident outcome)))
      (_publish process {"status" "done" "result" outcome}))
    (except [error Exception]
      ;; Only an unused continuation can be retried under the same request id.
      (when (and (is-not pending None) pending.pending) (raise))
      (_publish process {"status" "failed" "error" (str error)})
      (when (hasattr process "_error") (setv process._error error))))
  process)

(defn launch [program args [services None]]
  "Pin service bindings, then run a checked program until it waits, returns, or fails."
  (_drive (_Process program services) (fn [] (_start-process program #* args))))

(defn result [process]
  "Return the original value of a done process, without copying or rerunning it."
  (when (or (not process._evidence) (!= (get process._evidence -1 "status") "done"))
    (raise (RuntimeError "Process has not completed successfully.")))
  process._result)

(defn _await-child [process finish]
  (when (is-not process._wait None)
    (_lookup-wait process (get process._wait 0))
    (return (_AwaitNeed process finish)))
  (finish process))

(defn _await-completion [process]
  (_await-child process (fn [child] child)))

(defn _awaited-result [process]
  (when (and process._evidence (= (get process._evidence -1 "status") "failed"))
    (raise (RuntimeError (+ "Awaited process failed: " (get process._evidence -1 "error")))))
  (result process))

(defn await-result [process]
  "Return a completed child's value, or forward its waits through the calling process.

  Bind this capability explicitly in a checked program driven by launch.
  While it waits, handle the child's requests through the caller's request IDs."
  (_await-child process _awaited-result))

(defn observe [process]
  "Return detached state and evidence, the shared allowance, and process-local usage.

  Service IDs are revision IDs for stored handlers and process-local binding IDs
  for lexical closures. A forwarded request includes its issuer's service-id
  when pinned; services still describes only the observed process."
  (setv view (deepcopy (dict (get process._evidence -1)
                            :id process.id :evidence process._evidence)))
  (.update view {"revision" process._revision
                 "services" (dfor [name [service-id _]] (.items process._services) name service-id)
                 "budget" (when (is-not process._budget None) (.snapshot process._budget))
                 "usage" (.snapshot process._usage)})
  view)

(defn _lookup-wait [process request-id [forwarded-by None]]
  (setv wait process._wait)
  (when (or (is wait None) (is-not (type request-id) str)
            (!= request-id (get wait 0)))
    (raise (ValueError "Request id does not match the current wait.")))
  (when (is-not (current-thread) process._owner)
    (raise (RuntimeError "This process belongs to another thread.")))
  (when process._handling
    (raise (RuntimeError "This wait is already being handled.")))
  (when (is-not process._forwarded-by forwarded-by)
    (raise (RuntimeError "This wait is owned by a forwarding process.")))
  (get wait 1))

(defn checkpoint [process request-id program]
  "Export the current owned wait without consuming its continuation."
  (prog_checkpoint.freeze (_lookup-wait process request-id) program))

(defn restore [program payload [resolve-revision None] [services None]]
  "Validate a checkpoint and publish its wait at a fresh address without starting the program."
  (setv pending (prog_checkpoint.thaw payload program :resolve-revision resolve-revision))
  (_drive (_Process program services) (fn [] pending)))

(defn handle! [process request-id handler]
  "Pass the pending suspension to handler, which must consume it and return the next evaluator state."
  (_handle-wait process request-id handler))

(defn _handle-wait [process request-id handler [forwarded-by None]]
  (setv pending (_lookup-wait process request-id forwarded-by))
  (pending._continuation)
  ;; Block re-entry without retiring the wait before the handler accepts it.
  (setv process._handling True)
  (try
    (_drive process (fn [] (handler pending)) pending)
    (finally (setv process._handling False))))

(defn serve! [process request-id expected-revision-id]
  "Dispatch the current request only if its admitted service matches the expected ID."
  (setv pending (_lookup-wait process request-id)
        [service-id target] (_request-service process pending))
  (when (or (is-not (type expected-revision-id) str)
            (!= service-id expected-revision-id))
    (raise (ValueError "No matching pinned service for this request.")))
  (handle! process request-id (fn [wait] (wait.call target #* wait.request.args))))

(defn cancel! [process request-id]
  "Cancel the current request without running its continuation."
  (setv pending (_lookup-wait process request-id))
  (pending._discard)
  (_publish process {"status" "cancelled"})
  process)

(defn reply! [process request-id value]
  "Supply the named request's result and drive the same process onward."
  (handle! process request-id (fn [pending] (pending.resume value))))

(defn fail! [process request-id reason]
  "Retire the named wait without running its continuation."
  (_lookup-wait process request-id)
  (setv process._handling True)
  (try
    (_publish process {"status" "failed" "error" (str reason)})
    (finally (setv process._handling False)))
  process)

(defn run-supervised [program args [on-request None] [supervisor None]]
  "Drive a checked process on this thread, supervising only authorization waits.

  Auto-authorize when no supervisor is supplied. Route other requests to the
  ordinary suspension handler, and propagate the original execution error."
  (defn drive []
    (setv process (_Process program None) process._error None)
    (try
      (_drive process (fn [] (_start-process program #* args)))
      (while (is-not process._wait None)
        (setv [ident pending] process._wait need pending.request)
        (cond
          (isinstance need AuthorizationNeed)
          (if (is supervisor None)
            (reply! process ident need.authorization)
            (do
              (supervisor process)
              (when (and (is-not process._wait None) (= ident (get process._wait 0)))
                (raise (RuntimeError "Supervisor returned without answering the authorization request.")))))
          (is on-request None)
          (raise (RuntimeError f"No handler for checked request: {need.name}."))
          (not pending.pending)
          (raise (RuntimeError "Handler returned a consumed suspension."))
          True (handle! process ident on-request)))
      (when (is-not process._error None) (raise process._error))
      (result process)
      (finally
        (when (is-not process._wait None)
          (cancel! process (get process._wait 0)))
        (del process._error))))
  (_with-process-driver drive))

(defn fallback-supervisor []
  "Load the checked supervisor for an ordered list of pinned workers and their arguments."
  (import prog_library [library])
  (defn no-workers []
    (raise (ValueError "Fallback supervisor requires at least one worker.")))
  (library "fallback-supervisor"
    {"launch" launch "observe" observe "result" result
     "await-completion" _await-completion "await-result" await-result
     "no-workers" no-workers}))

(defn retry-supervisor []
  "Load the checked supervisor for a pinned worker, its arguments, and an attempt limit."
  (import prog_library [library])
  (library "retry-supervisor"
    {"launch" launch "observe" observe "result" result "dict" dict
     "record!" (fn [attempts observation] (.append attempts observation))}))
