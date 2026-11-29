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

(defclass RunBudget []
  (defn __init__ [self tokens seconds]
    (for [n [tokens seconds]]
      (when (and (is-not n None) (not (and (is (type n) int) (> n 0))))
        (raise (ValueError "Run budgets must be positive integers."))))
    (setv self.tokens tokens self.seconds seconds self.start (monotonic)
          self.held 0 self.charged 0 self.lock (Lock))
    None)

  (defn time-left [self]
    (when (is-not self.seconds None)
      (- self.seconds (- (monotonic) self.start))))

  (defn reserve [self n]
    (with [self.lock]
      (when (and (is-not self.tokens None) (> (+ n self.held self.charged) self.tokens))
        (raise (ValueError f"Run token budget cannot reserve {n} tokens ({(- self.tokens self.held self.charged)} available).")))
      (+= self.held n)))

  (defn settle [self n usage]
    (setv actual (_actual-charge usage))
    (with [self.lock]
      (-= self.held n)
      (+= self.charged (if (is actual None) n actual))))

  (defn snapshot [self]
    (with [self.lock]
      (setv view {})
      (when (is-not self.tokens None)
        (.update view {"run-tokens" self.tokens "tokens-charged" self.charged "tokens-reserved" self.held
                       "tokens-left" (max 0 (- self.tokens self.held self.charged))}))
      (when (is-not self.seconds None)
        (.update view {"run-seconds" self.seconds "seconds-left" (round (max 0 (.time-left self)) 3)}))
      view)))

(defn [contextmanager] run-budget [tokens seconds]
  "The host opens this scope once. pmap copies the binding, sharing the ledger."
  (setv token (.set active (RunBudget tokens seconds)))
  (try (yield (.get active)) (finally (.reset active token))))

(defn time-limit [[maximum None]]
  (setv budget (.get active) left (when budget (.time-left budget)))
  (when (is left None) (return maximum))
  (when (<= left 0) (raise (ValueError "Run wall-clock budget exhausted.")))
  (if (is maximum None) left (min left maximum)))

(defn [contextmanager] model-reservation [invoke policy prompt [stage None]]
  (setv budget (.get active) ledger (.get _active-usage)
        metered (and (is-not budget None) (is-not budget.tokens None)))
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
