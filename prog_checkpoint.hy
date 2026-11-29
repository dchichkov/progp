"""Portable checkpoints for a single root frame at a direct host call.

Locals and request arguments are JSON scalars and acyclic lists. Stack slots
can also hold the root itself or named host capabilities. List aliases among
these values survive round trips. Capability maps contain host callables or
JSON scalars; callable aliases must have the same shape after rebinding.
The codec checks structure and compatibility, not authenticity or host
behavior. Use an integrity-checked store for the payload and simulator state.
"""

(import json)
(import hashlib [sha256])
(import math [isfinite])
(import types [MappingProxyType])
(import hy.models [Symbol])
(import prog_eval [Need Suspension _Closure _call-frame])

(setv _version 1
      _depth-limit 64
      _data-limit 1048576
      _fields #{"version" "program" "source_hash" "initial_fuel" "fuel"
                "caps" "cap" "pc" "site" "name" "args" "request"
                "locals" "stack" "lists"})

(defn _fail [message]
  (raise (ValueError (+ "Checkpoint: " message))))

(defn _source-text [form] (.removeprefix (hy.repr form) "'"))

(defn _source-hash [program]
  (.hexdigest (sha256 (.encode (_source-text program.form) "utf-8" "surrogatepass"))))

(defn _scalar [value]
  (setv kind (type value))
  (or (is value None) (in kind #(bool str))
      (and (is kind int) (<= (.bit-length value) 2048))
      (and (is kind float) (isfinite value))))

(defn _charge [budget value depth]
  (setv (get budget 0) (- (get budget 0) 1
                          (if (is (type value) str) (len value) 0)))
  (when (or (> depth (+ _depth-limit 4)) (< (get budget 0) 0))
    (_fail "data size or nesting limit exceeded.")))

(defn _copy-json [value budget depth]
  ;; Exact builtin types only: no coercions, object hooks, or custom iteration.
  (_charge budget value depth)
  (cond
    (_scalar value) value
    (is (type value) list) (lfor item value (_copy-json item budget (+ depth 1)))
    (is (type value) dict)
    (do
      (setv result {})
      (for [[key item] (.items value)]
        (when (is-not (type key) str) (_fail "expected a string object key."))
        (_charge budget key depth)
        (setv (get result key) (_copy-json item budget (+ depth 1))))
      result)
    True (_fail "unsupported JSON value.")))

(defn _array [value message]
  (when (is-not (type value) list) (_fail message))
  value)

(defn _profile [program]
  (when (not (and (is (type program) _Closure) (is-not program.form None)))
    (_fail "expected a compiled root program."))
  (when (any (gfor [op _] program._code (= op "closure")))
    (_fail "nested closures are not supported."))
  (setv caps (get program._env 0) shape [] host-names {})
  (for [name (sorted caps)]
    (setv value (get caps name))
    (cond
      (and (callable value) (is-not (type value) _Closure))
      (.append shape [name "host" (.setdefault host-names (id value) name)])
      (_scalar value) (.append shape [name (getattr (type value) "__name__") value])
      True (_fail (+ "unsupported capability value: " name))))
  #(caps shape host-names))

(defn _position [program caps pc]
  ;; Compile-time control flow is forward-only in a single frame. Walk its
  ;; shapes without executing any op. Both arms join with the same layout.
  (setv code program._code)
  (when (not (and (is (type pc) int) (<= 1 pc (- (len code) 1))))
    (_fail "invalid program counter."))
  (setv target (- pc 1) [op arg] (get code target))
  (when (!= op "apply") (_fail "program counter is not after an application."))
  (setv [arity form] arg head (get form 0))
  (when (is-not (type head) Symbol)
    (_fail "suspension must come from a direct host capability call."))
  (setv cap (str head) states {0 #(0 None 0)})
  (for [i (range pc)]
    (setv [height scope spent] (.pop states i) spent (+ spent 1))
    (when (= i target)
      (setv names [])
      (while (is-not scope None)
        (setv [name scope] scope)
        (.append names name))
      (.reverse names)
      (when (or (in cap names) (in cap program._params) (= cap program._name)
                (not (and (in cap caps) (callable (get caps cap)))))
        (_fail "application does not name an unshadowed host capability."))
      (return #((- height arity 1) names spent cap (_source-text form))))
    (setv [op arg] (get code i) next (+ i 1) branch None)
    (cond
      (in op #("constant" "load")) (+= height 1)
      (= op "drop") (-= height 1)
      (= op "vector") (+= height (- 1 arg))
      (= op "apply") (-= height (get arg 0))
      (= op "bind") (do (-= height 1) (setv scope #(arg scope)))
      (= op "unbind") (for [_ (range arg)] (setv scope (get scope 1)))
      (= op "jump") (setv next arg)
      (= op "jump-if-false") (do (-= height 1) (setv branch arg))
      True (_fail "unsupported instruction in root frame."))
    (for [dest (if (is branch None) [next] [next branch])]
      (when (or (not (in dest states)) (< spent (get states dest 2)))
        (setv (get states dest) #(height scope spent))))))

(defn _fuel [remaining program minimum]
  (when (not (and (is (type remaining) int)
                  (<= 0 remaining (- program._fuel minimum))))
    (_fail "invalid remaining fuel.")))

(defn _locals [program env names]
  (setv values [])
  (for [name (reversed names)]
    (setv [layer env] env)
    (.append values (get layer name)))
  (.reverse values)
  (setv [root parent] env)
  (when (or (is-not parent program._env)
            (and (not (in program._name program._params))
                 (is-not (get root program._name) program)))
    (_fail "root environment does not belong to the supplied program."))
  (+ (lfor name program._params (get root name)) values))

(defn _list-depth [row depths]
  (setv depth 1)
  (for [item row]
    (when (is (type item) list)
      (setv depth (max depth (+ 1 (get depths (get item 0)))))))
  (when (> depth _depth-limit) (_fail "list nesting limit exceeded."))
  (.append depths depth))

(defn _packer [rows]
  ;; Values are scalars or [list-id]. Rows use backward references only.
  (setv seen {} depths [] budget [_data-limit])
  (defn pack [value [depth 0]]
    (_charge budget value depth)
    (when (_scalar value) (return value))
    (when (is-not (type value) list) (_fail "expected a JSON scalar or list."))
    (setv key (id value))
    (when (in key seen)
      (setv index (get seen key))
      (when (is index None) (_fail "cyclic list."))
      (return [index]))
    (setv (get seen key) None
          row (lfor item value (pack item (+ depth 1)))
          index (len rows))
    (_list-depth row depths)
    (.append rows row)
    (setv (get seen key) index)
    [index])
  pack)

(defn _unpack [value rows]
  (when (_scalar value) (return value))
  (when (not (and (is (type value) list) (= (len value) 1)
                  (is (type (get value 0)) int) (<= 0 (get value 0) (- (len rows) 1))))
    (_fail "invalid list reference."))
  (get rows (get value 0)))

(defn _restore-lists [wire]
  (setv rows [] depths [])
  (for [row (_array wire "invalid list table.")]
    (setv restored (lfor item (_array row "invalid list row.") (_unpack item rows)))
    (_list-depth row depths)
    (.append rows restored))
  rows)

(defn _stack-value [item program caps rows]
  (when (and (is (type item) list) item)
    (cond
      (= item ["self"]) (return program)
      (and (= (len item) 2) (= (get item 0) "host")
           (is (type (get item 1)) str))
      (do
        (setv name (get item 1))
        (when (not (and (in name caps) (callable (get caps name))))
          (_fail "unknown host capability reference."))
        (return (get caps name)))))
  (_unpack item rows))

(defn _request-name [name]
  (when (not (and (is (type name) str) name))
    (_fail "invalid request name.")))

(defn freeze [pending program]
  "Copy a pending continuation to JSON data without consuming it."
  (when (is-not (type pending) Suspension) (_fail "expected a suspension."))
  (setv [budget [[code pc env fuel] stack callers]] (pending._continuation)
        [caps shape host-names] (_profile program))
  (when callers (_fail "caller frames are not supported."))
  (when (or (is-not code program._code) (!= fuel program._fuel))
    (_fail "suspension does not belong to the supplied root program."))
  (setv [height names spent cap site] (_position program caps pc)
        remaining (get budget 0)
        request pending.request)
  (_fuel remaining program spent)
  (when (or (!= (len stack) height) (is-not pending._callee (get caps cap)))
    (_fail "suspended application does not match the root call site."))
  (when (or (is-not (type request) Need) (is-not (type request.args) tuple))
    (_fail "invalid Need request."))
  (_request-name request.name)
  (setv rows [] pack (_packer rows)
        locals-wire (lfor value (_locals program env names) (pack value))
        stack-wire (lfor value stack
                     (cond
                       (is value program) ["self"]
                       (in (id value) host-names) ["host" (get host-names (id value))]
                       True (pack value)))
        args-wire (lfor value request.args (pack value)))
  (_copy-json {"version" _version "program" program._name
               "source_hash" (_source-hash program) "initial_fuel" program._fuel
               "fuel" remaining "caps" shape "cap" cap "pc" pc "site" site
               "name" request.name "args" (list request.args)
               "request" [request.name args-wire]
               "locals" locals-wire "stack" stack-wire "lists" rows}
              [_data-limit] 0))

(defn thaw [payload program]
  "Validate a checkpoint and create a new thread-owned continuation without running it."
  (setv data (_copy-json payload [_data-limit] 0))
  (when (not (and (is (type data) dict) (= (set data) _fields)))
    (_fail "invalid payload fields."))
  (when (not (and (is (type (get data "version")) int) (= (get data "version") _version)))
    (_fail "unsupported version."))
  (setv [caps shape _] (_profile program))
  (when (!= (get data "program") program._name) (_fail "program name mismatch."))
  (when (!= (get data "source_hash") (_source-hash program)) (_fail "program source mismatch."))
  (when (not (and (is (type (get data "initial_fuel")) int)
                  (= (get data "initial_fuel") program._fuel)))
    (_fail "original fuel mismatch."))
  (when (!= (get data "caps") shape) (_fail "capability shape mismatch."))
  (setv pc (get data "pc") [height names spent cap site] (_position program caps pc)
        remaining (get data "fuel") name (get data "name"))
  (_fuel remaining program spent)
  (_request-name name)
  (when (or (!= site (get data "site")) (!= cap (get data "cap")))
    (_fail "call site or capability mismatch."))
  (setv local-wire (_array (get data "locals") "invalid locals.")
        stack-wire (_array (get data "stack") "invalid operand stack.")
        request-wire (_array (get data "request") "invalid request record.")
        nparams (len program._params))
  (when (!= (len local-wire) (+ nparams (len names))) (_fail "lexical layout mismatch."))
  (when (!= (len stack-wire) height) (_fail "operand stack height mismatch."))
  (when (or (!= (len request-wire) 2) (!= (get request-wire 0) name))
    (_fail "request name mismatch."))
  (setv rows (_restore-lists (get data "lists"))
        args (lfor value (_array (get request-wire 1) "invalid request arguments.")
               (_unpack value rows))
        locals (lfor value local-wire (_unpack value rows))
        stack (lfor value stack-wire (_stack-value value program caps rows)))
  ;; Bound the expanded request before comparing it to its public JSON view.
  ;; Compare encodings so True, 1, and 1.0 are not interchangeable.
  (setv summary (_copy-json args [_data-limit] 0))
  (when (!= (json.dumps summary :ensure_ascii False)
            (json.dumps (get data "args") :ensure_ascii False))
    (_fail "request arguments mismatch."))
  (setv env (get (_call-frame program (cut locals 0 nparams)) 2))
  (for [[binding value] (zip names (cut locals nparams None))]
    (setv env #((MappingProxyType {binding value}) env)))
  (Suspension (Need name #* args) [remaining]
              #(#(program._code pc env program._fuel) stack []) (get caps cap)))
