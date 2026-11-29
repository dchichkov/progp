"One operator allowance shared by every worker in a project invocation."
(import time [monotonic])
(import contextlib [contextmanager])
(import contextvars [ContextVar])
(import threading [Lock])
(import coder_context [estimate usage :as provider-usage])

(setv active (ContextVar "articoder_run_budget" :default None)
      _active-usage (ContextVar "articoder_process_usage" :default None))

(defn _actual-charge [usage]
  (setv inputs (.get usage "input_tokens") outputs (.get usage "output_tokens"))
  (when (and (is (type inputs) int) (is (type outputs) int)) (+ inputs outputs)))

(defclass UsageLedger []
  "One process's provider usage, grouped by audit request stage."
  (defn __init__ [self]
    (setv self.stages {} self.lock (Lock))
    None)

  (defn record [self stage usage projected]
    (setv delta (dfor [name value] (.items (provider-usage {"usage" usage}))
                      :if (is (type value) int) (+ name "_tokens") value))
    ;; A partial receipt still reports its known counts, but settles at the estimate.
    (when (is (_actual-charge delta) None)
      (setv (get delta "estimated_tokens") projected))
    (with [self.lock]
      (setv totals (.setdefault self.stages stage {}))
      (for [[key value] (.items delta)]
        (setv (get totals key) (+ (.get totals key 0) value)))))

  (defn snapshot [self]
    (with [self.lock]
      (dfor [stage totals] (.items self.stages) stage (dict totals)))))

(defn [contextmanager] process-accounting [budget ledger]
  "Bind the process's own ledger and its captured, possibly absent allowance."
  (setv budget-token (.set active budget)
        usage-token (.set _active-usage ledger))
  (try (yield)
    (finally
      (.reset _active-usage usage-token)
      (.reset active budget-token))))

(defclass InsufficientTokens [ValueError]
  "The requested reservation exceeds the available tokens.")

(defclass RunBudget []
  (defn __init__ [self tokens seconds * [parent None]]
    (for [n [tokens seconds]]
      (when (and (is-not n None) (not (and (is (type n) int) (> n 0))))
        (raise (ValueError "Run budgets must be positive integers."))))
    (setv start (if (and parent (is seconds None)) parent.start (monotonic)))
    ;; Keep the start and duration of the earlier deadline together.
    (when (and parent (is-not parent.seconds None)
               (or (is seconds None) (>= seconds (- parent.seconds (- start parent.start)))))
      (setv seconds parent.seconds start parent.start))
    (setv self.tokens tokens self.seconds seconds self.start start
          self.held 0 self.charged 0 self.lock (if parent parent.lock (Lock))
          self.parent parent self.closed False)
    (when parent
      (when (is tokens None)
        (raise (ValueError "Token allocations must be positive integers.")))
      (.reserve parent tokens))
    None)

  (defn time-left [self]
    (when (is-not self.seconds None)
      (- self.seconds (- (monotonic) self.start))))

  (defn reserve [self n]
    (with [self.lock]
      (setv scope self)
      (while scope
        (when scope.closed
          (raise (ValueError "Run token budget allocation is closed.")))
        (setv scope scope.parent))
      (when (and (is-not self.tokens None) (> (+ n self.held self.charged) self.tokens))
        (raise (InsufficientTokens f"Run token budget cannot reserve {n} tokens ({(- self.tokens self.held self.charged)} available).")))
      (+= self.held n)))

  (defn _allocation-hold [self]
    ;; After exit, only already-admitted work retains a hold.
    (setv unspent (max 0 (- self.tokens self.charged)))
    (if self.closed (min unspent self.held) unspent))

  (defn _settle [self released actual]
    ;; The shared lock makes each conversion from hold to charge atomic up the tree.
    (setv before (when self.parent (._allocation-hold self)))
    (-= self.held released)
    (+= self.charged actual)
    (when self.parent
      (._settle self.parent (- before (._allocation-hold self)) actual)))

  (defn settle [self n usage]
    (setv actual (_actual-charge usage))
    (with [self.lock]
      (._settle self n (if (is actual None) n actual))))

  (defn _close-allocation [self]
    (with [self.lock]
      (when (not self.closed)
        (setv before (._allocation-hold self) self.closed True)
        (._settle self.parent (- before (._allocation-hold self)) 0))))

  (defn snapshot [self]
    (with [self.lock]
      (setv view {})
      (when (is-not self.tokens None)
        (.update view {"run-tokens" self.tokens "tokens-charged" self.charged "tokens-reserved" self.held
                       "tokens-left" (max 0 (- self.tokens self.held self.charged))}))
      (when (is-not self.seconds None)
        (.update view {"run-seconds" self.seconds "seconds-left" (round (max 0 (.time-left self)) 3)}))
      view)))

(defn used-tokens []
  "Return settled charges in the active scope, excluding reservations."
  (setv budget (.get active))
  (when (is-not budget None)
    (with [budget.lock] budget.charged)))

(defn [contextmanager] run-budget [tokens seconds]
  "The host opens this scope once. pmap copies the binding, sharing the ledger."
  (setv token (.set active (RunBudget tokens seconds)))
  (try (yield (.get active)) (finally (.reset active token))))

(defn [contextmanager] allocate [tokens * [seconds None]]
  "Hold child tokens and optionally shorten the active deadline for this host scope."
  (setv parent (.get active))
  (when (is parent None)
    (raise (ValueError "Token allocation requires an active run budget.")))
  (setv child (RunBudget tokens seconds :parent parent))
  (try
    (setv token (.set active child))
    (try (yield child) (finally (.reset active token)))
    (finally (._close-allocation child))))

(defn remaining-seconds []
  "Observe the active deadline without enforcing it."
  (setv budget (.get active) left (when budget (.time-left budget)))
  (when (is-not left None) (max 0 left)))

(defn time-limit [[maximum None]]
  (setv budget (.get active) left (when budget (.time-left budget)))
  (when (is left None) (return maximum))
  (when (<= left 0) (raise (ValueError "Run wall-clock budget exhausted.")))
  (if (is maximum None) left (min left maximum)))

(defn [contextmanager] model-reservation [invoke policy prompt [stage None]]
  (setv budget (.get active) ledger (.get _active-usage)
        metered (is-not budget None))
  (when (and (not metered) (is ledger None)) (yield {}) (return))
  (setv instructions (getattr (getattr invoke "invoke" invoke) "context_instructions" "")
        projected (+ (estimate (+ (len (.encode prompt)) (len (.encode instructions))))
                     (.get policy "output_limit" 4096))
        usage {})
  (when metered (.reserve budget projected))
  (try (yield usage)
    (finally
      (when metered (.settle budget projected usage))
      (when (is-not ledger None) (.record ledger stage usage projected)))))
