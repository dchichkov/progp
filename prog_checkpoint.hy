"""Portable checkpoints for a pending host call in a checked computation.

A checked call chain pins each program source and call site. All frames share
one remaining fuel counter and one list table. A call through a lexical slot
pins its stored callee by exact revision ID. Existing two-frame formats are unchanged.

Locals and request arguments are JSON scalars and acyclic lists. Stored-call
checkpoints also allow revision handles in locals and stack slots. Stack slots
can hold the root itself or named host capabilities. List aliases among
these values survive round trips. Capability maps contain host callables or
JSON scalars, plus the directly named helper in a nested caller's map.
Callable aliases must have the same shape after rebinding.
The codec checks structure and compatibility, not authenticity or host
behavior. Use an integrity-checked store for the payload and simulator state.
"""

(import json)
(import hashlib [sha256])
(import math [isfinite])
(import types [MappingProxyType])
(import hy.models [Symbol])
(import prog_eval [Need Suspension _Closure _as-closure _call-frame])

(setv _version 1
      _nested-version 2
      _stored-version 3
      _chain-version 4
      _stored-chain-version 5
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

(defn _check-program [program]
  (when (not (and (is (type program) _Closure) (is-not program.form None)))
    (_fail "expected a compiled program.")))

(defn _profile [program [helper None]]
  (_check-program program)
  (when (any (gfor [op _] program._code (= op "closure")))
    (_fail "nested closures are not supported."))
  (setv caps (get program._env 0) shape [] host-names {})
  (for [name (sorted caps)]
    (setv value (get caps name))
    (cond
      (and (is-not helper None) (is value helper))
      (.append shape [name "checked"])
      (and (callable value) (is-not (type value) _Closure))
      (.append shape [name "host" (.setdefault host-names (id value) name)])
      (_scalar value) (.append shape [name (getattr (type value) "__name__") value])
      True (_fail (+ "unsupported capability value: " name))))
  #(caps shape host-names))

(defn _position [program caps pc [allow-local False]]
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
      (setv local (or (in cap names) (in cap program._params)))
      (when (not (if local allow-local
                     (and (!= cap program._name) (in cap caps) (callable (get caps cap)))))
        (_fail "application does not name an unshadowed host capability."))
      (return #((- height arity 1) names spent cap (_source-text form))))
    (setv [op arg] (get code i) next (+ i 1) branch None)
    (cond
      (in op #("constant" "capability" "load")) (+= height 1)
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

(defn _plain-request [pending]
  (setv request pending.request)
  (when (or (is-not (type request) Need) (is-not (type request.args) tuple))
    (_fail "invalid Need request."))
  (_request-name request.name)
  request)

(defn _pack-stack [stack program hosts pack]
  (lfor value stack
    (cond
      (is value program) ["self"]
      (in (id value) hosts) ["host" (get hosts (id value))]
      True (pack value))))

(defn _layout [program position shape hosts]
  (setv [height names spent cap site] position)
  #(height names spent cap
    [program._name (_source-hash program) program._fuel shape cap site] hosts))

(defn _checked-layouts [program pcs [read-slot None]]
  ;; Follow compiled bindings, using the caller's lexical slot for stored callees.
  (setv layouts [] stored False)
  (for [[index pc] (enumerate pcs)]
    (_check-program program)
    (setv caps (get program._env 0)
          caller (< (+ index 1) (len pcs))
          [position slot] (if (and caller (is-not read-slot None))
                            (_stored-caller program pc)
                            #((_position program caps pc) None))
          direct (is slot None)
          callee (if direct
                   (get caps (get position 3))
                   (_stored-helper (read-slot index program (get position 1) slot))))
    (when (and caller (is-not (type callee) _Closure))
      (_fail "return site does not name a checked helper."))
    (when (not direct) (setv stored True))
    (setv [_ shape hosts] (_profile program (if (and caller direct) callee None)))
    (.append layouts #(program (_layout program position shape hosts)))
    (when caller (setv program callee)))
  #(layouts callee stored))

(defn _nested-layouts [program caller-pc pc]
  (setv [layouts _ _] (_checked-layouts program [caller-pc pc])
        [[_ caller] [helper active]] layouts)
  #(helper caller active))

(defn _host-aliases [caller active]
  (setv helper-hosts (get active 5))
  (lfor [key name] (.items (get caller 5)) :if (in key helper-hosts)
    [name (get helper-hosts key)]))

;; Version 3 pins a stored callee through its lexical slot at the caller's
;; return site. Direct revision values in frame locals and slots travel by ID.
(defn _stored-caller [program pc]
  (_check-program program)
  (setv site (_position program (get program._env 0) pc True)
        bindings (+ (list program._params) (get site 1))
        slots (dfor [index name] (enumerate bindings) name index))
  #(site (.get slots (get site 3))))

(defn _revision-wire [value]
  (import prog_store [stored-revision?])
  (when (stored-revision? value) {"revision" value.id}))

(defn _revision-reader [resolve]
  (import prog_store [stored-revision?])
  (when (not (callable resolve)) (_fail "a stored revision resolver is required."))
  (setv resolved {})
  (defn read-ref [wire]
    (when (not (and (is (type wire) dict) (= (set wire) #{"revision"})
                    (is (type (get wire "revision")) str) (get wire "revision")))
      (_fail "invalid stored revision reference."))
    (setv ident (get wire "revision"))
    (when (not (in ident resolved))
      (setv revision (resolve ident))
      (when (not (and (stored-revision? revision) (= revision.id ident)))
        (_fail "resolver did not return the pinned stored revision."))
      (setv (get resolved ident) revision))
    (get resolved ident))
  read-ref)

(defn _stored-helper [revision]
  (when (is (_revision-wire revision) None)
    (_fail "lexical call does not name a stored revision."))
  (_as-closure revision))

(defn _stored-layouts [program site revision pc]
  (setv helper (_stored-helper revision)
        [_ root-shape root-hosts] (_profile program)
        [caps shape hosts] (_profile helper))
  #(helper (_layout program site root-shape root-hosts)
    (_layout helper (_position helper caps pc) shape hosts)))

(defn _frame-wire [program frame slots layout pack [stored False]]
  (setv [code pc env fuel] frame)
  (when (or (is-not code program._code) (!= fuel program._fuel))
    (_fail "suspended frame does not belong to the pinned program."))
  (setv hosts (get layout 5))
  [pc (get layout 4)
   (lfor value (_locals program env (get layout 1))
     (or (and stored (_revision-wire value)) (pack value)))
   (if stored
     (lfor value slots
       (or (_revision-wire value) (get (_pack-stack [value] program hosts pack) 0)))
     (_pack-stack slots program hosts pack))])

(defn _check-chain-size [frames]
  ;; The wire's frame array is flat, so the JSON nesting limit cannot bound it.
  (when (not (<= 3 (len frames) _depth-limit))
    (_fail "invalid checked frame count.")))

(defn _chain-fuel [remaining program layouts]
  (_fuel remaining program (sum (gfor [_ layout] layouts (get layout 2)))))

(defn _chain-aliases [layouts]
  ;; Number host identities by first occurrence, including nonadjacent frames.
  (setv ids {})
  (lfor [_ layout] layouts
    (lfor key (get layout 5) (.setdefault ids key (len ids)))))

(defn _freeze-chain [pending program budget frames stack]
  (_check-chain-size frames)
  (defn read-slot [index owner names slot]
    (get (_locals owner (get frames index 2) names) slot))
  (setv [layouts callee stored] (_checked-layouts program
    (lfor frame frames (get frame 1)) read-slot)
        remaining (get budget 0))
  (when (or (is-not pending._callee callee)
            (!= (len stack) (sum (gfor [_ layout] layouts (get layout 0)))))
    (_fail "suspended application does not match the checked call chain."))
  (_chain-fuel remaining program layouts)
  (setv request (_plain-request pending) rows [] pack (_packer rows)
        wires [] offset 0)
  (for [[[owner layout] frame] (zip layouts frames)]
    (setv end (+ offset (get layout 0)))
    (.append wires (_frame-wire owner frame (cut stack offset end) layout pack stored))
    (setv offset end))
  (_copy-json {"version" (if stored _stored-chain-version _chain-version)
               "fuel" remaining "frames" wires
               "host_aliases" (_chain-aliases layouts)
               "request" [request.name (lfor value request.args (pack value))]
               "lists" rows}
              [_data-limit] 0))

(defn _freeze-nested [pending program budget frame stack callers]
  (when (> (len callers) 1)
    (return (_freeze-chain pending program budget (+ (list callers) [frame]) stack)))
  (setv caller-frame (get callers 0)
        caller-pc (get caller-frame 1)
        pc (get frame 1)
        [site slot] (_stored-caller program caller-pc)
        stored (is-not slot None))
  (setv [helper caller active]
    (if stored
      (_stored-layouts program site
        (get (_locals program (get caller-frame 2) (get site 1)) slot) pc)
      (_nested-layouts program caller-pc pc))
    split (get caller 0)
    remaining (get budget 0))
  (when (or (!= (len stack) (+ split (get active 0)))
            (is-not pending._callee (get (get helper._env 0) (get active 3))))
    (_fail "suspended application does not match the two call sites."))
  (_fuel remaining program (+ (get caller 2) (get active 2)))
  (setv request (_plain-request pending) rows [] pack (_packer rows))
  (_copy-json {"version" (if stored _stored-version _nested-version) "fuel" remaining
               "caller" (_frame-wire program caller-frame (cut stack 0 split) caller pack stored)
               "helper" (_frame-wire helper frame (cut stack split None) active pack stored)
               "host_aliases" (_host-aliases caller active)
               "request" [request.name (lfor value request.args (pack value))]
               "lists" rows}
              [_data-limit] 0))

(defn _wire-frame [wire]
  (when (!= (len (_array wire "invalid frame.")) 4) (_fail "invalid frame."))
  wire)

(defn _wire-local [wire slot]
  (setv values (_array (get wire 2) "invalid frame locals."))
  (when (or (is slot None) (>= slot (len values)))
    (_fail "missing lexical slot for the stored callee."))
  (get values slot))

(defn _restore-frame [program wire layout rows [read-ref None]]
  (setv [pc _ values slots] wire
        [height names _ _ _ host-names] layout
        arity (len program._params))
  (when (or (!= (len (_array values "invalid frame locals.")) (+ arity (len names)))
            (!= (len (_array slots "invalid frame stack.")) height))
    (_fail "invalid frame layout."))
  (defn revision-ref? [item]
    (and (is-not read-ref None) (is (type item) dict) (in "revision" item)))
  (setv values (lfor value values
                 (if (revision-ref? value) (read-ref value) (_unpack value rows)))
        [code _ env fuel] (_call-frame program (cut values 0 arity))
        caps (get program._env 0)
        hosts (dfor name (.values host-names) name (get caps name)))
  (for [[name value] (zip names (cut values arity None))]
    (setv env #((MappingProxyType {name value}) env)))
  #(#(code pc env fuel)
    (lfor item slots
      (if (revision-ref? item) (read-ref item) (_stack-value item program hosts rows)))))

(defn _check-frame-pin [wire layout]
  (setv pin (get wire 1))
  (when (or (!= pin (get layout 4)) (is-not (type (get pin 2)) int))
    (_fail "program or call site mismatch.")))

(defn _restore-request [data]
  (setv request (_array (get data "request") "invalid request."))
  (when (!= (len request) 2) (_fail "invalid request."))
  (setv [name args] request)
  (_request-name name)
  (setv rows (_restore-lists (get data "lists"))
        args (lfor item (_array args "invalid request arguments.") (_unpack item rows)))
  #((Need name #* args) rows))

(defn _thaw-chain [data program resolve-revision]
  (setv wires (_array (get data "frames") "invalid frames.")
        remaining (get data "fuel")
        stored (= (get data "version") _stored-chain-version))
  (_check-chain-size wires)
  (setv pcs (lfor wire wires (get (_wire-frame wire) 0))
        read-ref (if stored (_revision-reader resolve-revision) None))
  (defn read-slot [index _owner _names slot]
    (read-ref (_wire-local (get wires index) slot)))
  (setv [layouts callee has-stored] (_checked-layouts program pcs
    (if stored read-slot None)))
  (when (and stored (not has-stored))
    (_fail "stored call chain does not contain a lexical stored call."))
  (for [[wire [_ layout]] (zip wires layouts)]
    (_check-frame-pin wire layout))
  (when (!= (json.dumps (get data "host_aliases")) (json.dumps (_chain-aliases layouts)))
    (_fail "host aliases across frames do not match."))
  (_chain-fuel remaining program layouts)
  (setv [request rows] (_restore-request data) frames [] stack [])
  (for [[wire [owner layout]] (zip wires layouts)]
    (setv [frame slots] (_restore-frame owner wire layout rows read-ref))
    (.append frames frame)
    (.extend stack slots))
  (setv active (.pop frames))
  (Suspension request [remaining] #(active stack frames) callee))

(defn _thaw-nested [data program resolve-revision]
  (setv caller-wire (_wire-frame (get data "caller"))
        helper-wire (_wire-frame (get data "helper"))
        caller-pc (get caller-wire 0)
        pc (get helper-wire 0)
        remaining (get data "fuel")
        read-ref None)
  (setv [helper caller active]
    (if (= (get data "version") _stored-version)
      (do
        (setv [site slot] (_stored-caller program caller-pc)
              value (_wire-local caller-wire slot)
              read-ref (_revision-reader resolve-revision))
        (_stored-layouts program site (read-ref value) pc))
      (_nested-layouts program caller-pc pc)))
  (_check-frame-pin caller-wire caller)
  (_check-frame-pin helper-wire active)
  (when (!= (get data "host_aliases") (_host-aliases caller active))
    (_fail "host aliases across frames do not match."))
  (_fuel remaining program (+ (get caller 2) (get active 2)))
  (setv [request rows] (_restore-request data)
        [caller-frame caller-slots] (_restore-frame program caller-wire caller rows read-ref)
        [frame slots] (_restore-frame helper helper-wire active rows read-ref))
  (Suspension request [remaining]
    #(frame (+ caller-slots slots) [caller-frame])
    (get (get helper._env 0) (get active 3))))

(defn freeze [pending program]
  "Copy a pending continuation to JSON data without consuming it."
  (when (is-not (type pending) Suspension) (_fail "expected a suspension."))
  (setv [budget [frame stack callers]] (pending._continuation))
  (when callers (return (_freeze-nested pending program budget frame stack callers)))
  (setv [code pc env fuel] frame
        [caps shape host-names] (_profile program))
  (when (or (is-not code program._code) (!= fuel program._fuel))
    (_fail "suspension does not belong to the supplied root program."))
  (setv [height names spent cap site] (_position program caps pc)
        remaining (get budget 0))
  (_fuel remaining program spent)
  (when (or (!= (len stack) height) (is-not pending._callee (get caps cap)))
    (_fail "suspended application does not match the root call site."))
  (setv request (_plain-request pending)
        rows [] pack (_packer rows)
        locals-wire (lfor value (_locals program env names) (pack value))
        stack-wire (_pack-stack stack program host-names pack)
        args-wire (lfor value request.args (pack value)))
  (_copy-json {"version" _version "program" program._name
               "source_hash" (_source-hash program) "initial_fuel" program._fuel
               "fuel" remaining "caps" shape "cap" cap "pc" pc "site" site
               "name" request.name "args" (list request.args)
               "request" [request.name args-wire]
               "locals" locals-wire "stack" stack-wire "lists" rows}
              [_data-limit] 0))

(defn thaw [payload program [resolve-revision None]]
  "Validate and reopen a continuation without running it. Resolve stored references by exact ID."
  (setv data (_copy-json payload [_data-limit] 0))
  (when (and (is (type data) dict)
             (= (set data) #{"version" "fuel" "frames" "host_aliases" "request" "lists"})
             (is (type (get data "version")) int)
             (in (get data "version") #(_chain-version _stored-chain-version)))
    (return (_thaw-chain data program resolve-revision)))
  (when (and (is (type data) dict)
             (= (set data) #{"version" "fuel" "caller" "helper" "host_aliases" "request" "lists"})
             (is (type (get data "version")) int)
             (in (get data "version") #(_nested-version _stored-version)))
    (return (_thaw-nested data program resolve-revision)))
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
