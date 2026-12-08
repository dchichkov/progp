"""A checked, lexically scoped evaluator for a small subset of Hy.

Host-provided callables are trusted. The language has no ambient capabilities.
Fuel counts evaluator instructions, not work performed inside a host callable.
"""

(import hy)
(import hy.models [Expression Integer List String Symbol])
(import collections.abc [Mapping])
(import re)
(import threading [current-thread local])
(import types [MappingProxyType])

(setv _max-source 65536
      _max-depth 64
      _max-nodes 16384
      _invocation (local)
      _identifier (re.compile "[A-Za-z_+*/%<>=!?&|^@-][A-Za-z_0-9+*/%<>=!?&|^@-]*")
      _literals (MappingProxyType {"True" True "False" False "None" None})
      _reserved (frozenset ["defprog" "fn" "let" "do" "if" "quote"
                           "import" "require" "defmacro" "defreader" "py" "pys"]))

(defclass FuelExhausted [RuntimeError])

(defclass Need []
  "A request returned by a host capability in place of a result."
  (defn __init__ [self name #* args]
    (setv self.name name self.args args)))

(defclass RepairNeed [Need]
  "An in-memory request to replace a failed, retry-safe operation."
  (defn __init__ [self name failure #* args]
    (.__init__ (super) name #* args)
    (setv self.failure failure)))

(defclass AuthorizationNeed [Need]
  "A request that authorizes continuing, not substituting a result or program."
  (setv authorization "run"))

(defclass Suspension []
  "A paused application with a single-use continuation owned by its thread."
  (defn __init__ [self request budget state [callee None]]
    (setv self.request request
          self._callee callee
          self._owner (current-thread)
          self._pending [#(budget state)]))

  (defn [property] pending [self]
    "Whether this suspension still has an unused continuation."
    (bool self._pending))

  (defn _check-owner [self]
    (when (is-not (current-thread) self._owner)
      (raise (RuntimeError "This suspension belongs to another thread."))))

  (defn _discard [self]
    ;; Unlike resuming, discarding is safe during another checked invocation.
    (self._check-owner)
    (.clear self._pending))

  (defn _continuation [self [consume False]]
    (self._check-owner)
    (when (is-not (getattr _invocation "budget" None) None)
      (raise (RuntimeError "Cannot resume during an active program invocation.")))
    (try
      (if consume (.pop self._pending) (get self._pending 0))
      (except [IndexError]
        (raise (RuntimeError "This suspension has already been resumed.") :from None))))

  (defn [property] remaining-fuel [self]
    "Read the shared instruction balance of this pending call on its owner thread."
    (setv [budget _] (self._continuation))
    (get budget 0))

  (defn resume [self value]
    "Supply the application's result and continue evaluation."
    (when (and (isinstance self.request AuthorizationNeed)
               (not (and (is (type value) str) (= value self.request.authorization))))
      (self._continuation)
      (raise (ValueError "Authorization requires the reply 'run'.")))
    (setv [budget [frame stack callers]] (self._continuation True))
    (.append stack value)
    (_with-budget budget _evaluate budget True #(frame stack callers)))

  (defn call [self closure #* args]
    "Run a checked program in place of the application's missing result."
    (self._continuation)
    (when (isinstance self.request AuthorizationNeed)
      (raise (TypeError "An authorization request must be answered with a reply.")))
    (setv closure (_as-closure closure))
    (when (is closure None)
      (raise (TypeError "Suspension.call expects a checked program.")))
    ;; Prepare the frame (including its arity check) before claiming the VM.
    (setv callee (_call-frame closure args)
          [budget [caller stack callers]] (self._continuation True))
    (.append callers caller)
    (_with-budget budget _evaluate budget True #(callee stack callers)))

  (defn start-child [self program #* args]
    "Start a separate checked call with shared fuel, leaving this wait pending."
    (setv [budget _] (self._continuation)
          closure (_as-closure program))
    (when (isinstance self.request AuthorizationNeed)
      (raise (TypeError "An authorization request must be answered with a reply.")))
    (when (is closure None)
      (raise (TypeError "Suspension.start_child expects a checked program.")))
    (_with-budget budget _run closure args True)))

(defn _entry-budget [closure]
  (or (getattr _invocation "parked" None) [closure._fuel]))

(defn fuel-left []
  "Return the remaining instruction allowance during the current checked call."
  (setv budget (getattr _invocation "budget" None))
  (when (is budget None)
    (raise (RuntimeError "Fuel can only be read during a checked invocation.")))
  (get budget 0))

(defn _with-process-driver [drive]
  ;; A host call can drive a child to completion before returning to its VM.
  ;; Park the caller between child invocations, but keep their fuel shared.
  (setv outer (getattr _invocation "budget" None))
  (when (is outer None) (return (drive)))
  (setv parked (getattr _invocation "parked" None)
        _invocation.parked outer)
  (del _invocation.budget)
  (try
    (drive)
    (finally (setv _invocation.budget outer _invocation.parked parked))))

(defn _start-process [program #* args]
  ;; Each process gets a separate VM; a nested one shares its caller's fuel.
  (setv closure (_as-closure program))
  (when (is closure None)
    (raise (TypeError "start expects a checked program.")))
  (if (is (getattr _invocation "budget" None) None)
    (_with-budget (_entry-budget closure) _run closure args True)
    (_run closure args True)))

(defn _with-budget [budget run #* args]
  ;; Only entered when there is no active invocation on this thread.
  (setv _invocation.budget budget)
  (try
    (run #* args)
    (finally (del _invocation.budget))))

(defn _source-location [source offset]
  (setv newline (chr 10)
        line (+ 1 (.count source newline 0 offset))
        column (- offset (.rfind source newline 0 offset)))
  f"line {line}, column {column}")

(defn _scan [source]
  ;; Run before the Hy reader. Only plain double-quoted strings, comments,
  ;; parentheses, brackets and the apostrophe shorthand can affect nesting.
  (setv delimiters [] depth 0 pending 0 atom False
        quoted False escaped False comment False
        newline (chr 10) double-quote (chr 34) backslash (chr 92))
  (for [[offset c] (enumerate source)]
    (cond
      comment
      (when (= c newline) (setv comment False))

      quoted
      (cond
        escaped (setv escaped False)
        (= c backslash) (setv escaped True)
        (= c double-quote) (setv quoted False))

      (.isspace c)
      (setv atom False)

      (= c ";")
      (setv comment True atom False)

      (= c double-quote)
      (do
        (when atom (raise (ValueError "Only unprefixed strings are allowed.")))
        (setv quoted True pending 0))

      (in c "#`~{}")
      (raise (ValueError "Unsupported reader syntax."))

      (= c "'")
      (setv pending (+ pending 1) atom False)

      (in c "([")
      (do
        (.append delimiters #((if (= c "(") ")" "]") depth offset))
        (setv depth (+ depth pending 1) pending 0 atom False))

      (in c ")]")
      (do
        (when (or pending (not delimiters))
          (raise (ValueError f"Unexpected closing delimiter {(repr c)} at {(_source-location source offset)}.")))
        (setv [closing depth opener] (.pop delimiters))
        (when (!= closing c)
          (raise (ValueError (+ f"Mismatched delimiters at {(_source-location source offset)}. "
                                f"Found {(repr c)}, expected {(repr closing)} for the opener at {(_source-location source opener)}."))))
        (setv atom False))

      True
      (setv atom True pending 0))
    (when (> (+ depth pending) _max-depth)
      (raise (ValueError "Source nesting limit exceeded."))))
  (when (or quoted pending)
    (raise (ValueError "Incomplete program source.")))
  (when delimiters
    (setv [closing _ opener] (get delimiters -1))
    (raise (ValueError f"Incomplete program source. Expected {(repr closing)} for the opener at {(_source-location source opener)}."))))

(defn _symbol-spelling [name]
  (and (not (.startswith name "__")) (_identifier.fullmatch name)))

(defn _binding-spelling [name]
  (and (_symbol-spelling name) (not (in name _reserved)) (not (in name _literals))))

(defn _binding-name [node]
  (when (not (and (is (type node) Symbol) (_binding-spelling (str node))))
    (raise (ValueError "Expected a valid binding name.")))
  (str node))

(defn _parameters [node]
  (when (is-not (type node) List)
    (raise (ValueError "Parameters must be a vector of names.")))
  (setv names [] seen (set))
  (for [item node]
    (setv name (_binding-name item))
    (when (in name seen) (raise (ValueError (+ "Duplicate parameter: " name))))
    (.add seen name)
    (.append names name))
  (tuple names))

(defn _signature [form]
  (when (not (and (is (type form) Expression) (>= (len form) 4)
                  (is (type (get form 0)) Symbol) (= (str (get form 0)) "defprog")))
    (raise (ValueError "Expected (defprog name [parameters] expression ...).")))
  #((_binding-name (get form 1)) (_parameters (get form 2)) (cut form 3 None)))

(defn _check-tree [form]
  ;; Also check callers that supply a Hy model directly. Under quote, nodes
  ;; are inert data, but the same model whitelist and limits still apply.
  (setv remaining _max-nodes)
  (defn visit [node depth]
    (nonlocal remaining)
    (setv remaining (- remaining 1))
    (when (< remaining 0) (raise (ValueError "Form node limit exceeded.")))
    (when (> depth _max-depth) (raise (ValueError "Form nesting limit exceeded.")))
    (setv kind (type node))
    (cond
      (in kind #(Expression List))
      (for [child node] (visit child (+ depth 1)))

      (is kind Symbol)
      (when (not (_symbol-spelling (str node)))
        (raise (ValueError "Unsupported symbol syntax.")))

      (not (in kind #(Integer String)))
      (raise (ValueError "Unsupported form or literal type."))))
  (visit form 1))

(defclass _CheckedReader [hy.HyReader]
  (defn fill-pos [self model start]
    ;; Hy has already positioned each explicitly parsed child. Its default
    ;; fill_pos copies an entire subtree at every closing bracket to position
    ;; synthesized children such as the symbol introduced by an apostrophe.
    (if (and (in (type model) #(Expression List))
             (all (gfor child model (hasattr child "reader"))))
      (do
        (setv [model.start-line model.start-column] start
              [model.end-line model.end-column] self.pos)
        ;; Nested containers in the default reader don't keep a reader handle.
        (for [child model :if (in (type child) #(Expression List))]
          (del child.reader))
        model)
      (.fill-pos (super) model start))))

(defn read-form [source]
  "Read exactly one form without installing or invoking reader macros."
  (when (not (and (is (type source) str) (<= (len source) _max-source)))
    (raise (ValueError "Expected a source string within the size limit.")))
  ;; Scan and read the same text, with the same comment line endings.
  (setv cr (chr 13) lf (chr 10)
        source (.replace (.replace source (+ cr lf) lf) cr lf))
  (_scan source)
  (setv end (object))
  (try
    (setv forms (iter (hy.read-many source :reader (_CheckedReader)))
          form (next forms end)
          extra (next forms end))
    (except [err Exception]
      (raise (ValueError "Invalid program reader syntax.") :from err)))
  (when (or (is form end) (is-not extra end))
    (raise (ValueError "Expected exactly one program form.")))
  (_check-tree form)
  form)

(defn read-prog [source]
  (setv form (read-form source))
  (_signature form)
  form)

(defn _emit [code op [operand None]]
  (setv index (len code))
  (.append code #(op operand))
  index)

(defn _sequence [body scope code]
  (if body
    (do
      (for [expr (cut body 0 -1)]
        (_compile-expr expr scope code)
        (_emit code "drop"))
      (_compile-expr (get body -1) scope code))
    (_emit code "constant" None)))

(defclass _Code [list]
  "Instruction buffer with compile-time context; only its instructions are kept."
  (defn __init__ [self caps resolve-revision]
    (.__init__ (super))
    (setv self.caps caps self.resolve-revision resolve-revision)))

(defclass _Slots [dict]
  "Lexical names and their positions in the active call frame."
  (defn __init__ [self [parent None]]
    (.__init__ (super) (or parent {}))
    ;; Slot zero holds the program's capability mapping.
    (setv self.next-slot (if (is parent None) 1 parent.next-slot)))

  (defn bind [self name]
    (setv (get self name) self.next-slot)
    (+= self.next-slot 1)))

(defn _compile-body [body scope caps resolve-revision]
  (setv code (_Code caps resolve-revision))
  (_sequence body scope code)
  (_emit code "return")
  (tuple code))

(defn _capture-slots [code limit]
  "Find enclosing slots read directly or captured by a nested function."
  (setv captures {})
  (for [[op operand] code]
    (for [[name slot] (cond (= op "load") #(operand)
                            (= op "closure") (get operand 3)
                            True #())]
      (when (< slot limit) (setv (get captures name) slot))))
  (tuple (.items captures)))

(defn _compact-fn [code outer-size]
  ;; A closure pins only its referenced values. Its new call frame begins
  ;; with capabilities, these captures, then its arguments and local lets.
  (setv captures (_capture-slots code outer-size)
        indices (dfor [i [_ slot]] (enumerate captures 1) slot i)
        first-local (+ 1 (len captures))
        result [])
  (defn translate [binding]
    (setv [name slot] binding)
    #(name (if (< slot outer-size) (get indices slot) (+ first-local (- slot outer-size)))))
  (for [[op operand] code]
    (cond
      (= op "load") (setv operand (translate operand))
      (= op "closure") (setv [params body form nested] operand
                              operand #(params body form (tuple (map translate nested)))))
    (.append result #(op operand)))
  #((tuple result) captures))

(defn _compile-expr [node scope code]
  (setv kind (type node))
  (cond
    (is kind Integer) (_emit code "constant" (int node))
    (is kind String) (_emit code "constant" (str node))
    (is kind Symbol)
    (do
      (setv name (str node))
      (cond
        (in name _literals) (_emit code "constant" (get _literals name))
        (in name scope) (_emit code "load" #(name (get scope name)))
        (in name code.caps) (_emit code "capability" #(name (get code.caps name)))
        True (raise (ValueError (+ "Unbound name: " name)))))

    (is kind List)
    (do
      (for [item node] (_compile-expr item scope code))
      (_emit code "vector" (len node)))

    True
    (do
      (when (not node) (raise (ValueError "An application needs an operator.")))
      (setv head (get node 0)
            tag (if (is (type head) Symbol) (str head) None))
      (cond
        (and (= tag "stored-revision") (is-not code.resolve-revision None)
             (not (in tag scope)) (not (in tag code.caps)))
        (do
          (when (not (and (= (len node) 2) (is (type (get node 1)) String)))
            (raise (ValueError "stored-revision takes one literal revision ID string.")))
          (_emit code "constant" (code.resolve-revision (str (get node 1)))))

        (= tag "quote")
        (do
          (when (!= (len node) 2) (raise (ValueError "quote takes one form.")))
          (_emit code "constant" (get node 1)))

        (= tag "if")
        (do
          (when (!= (len node) 4) (raise (ValueError "if takes a test and two arms.")))
          (_compile-expr (get node 1) scope code)
          (setv branch (_emit code "jump-if-false"))
          (_compile-expr (get node 2) scope code)
          (setv done (_emit code "jump"))
          (setv (get code branch) #("jump-if-false" (len code)))
          (_compile-expr (get node 3) scope code)
          (setv (get code done) #("jump" (len code))))

        (= tag "do")
        (_sequence (cut node 1 None) scope code)

        (= tag "fn")
        (do
          (when (< (len node) 3) (raise (ValueError "fn needs parameters and a body.")))
          (setv params (_parameters (get node 1)) inner (_Slots scope))
          (for [name params] (.bind inner name))
          (setv [body captures] (_compact-fn
            (_compile-body (cut node 2 None) inner code.caps code.resolve-revision) scope.next-slot))
          (_emit code "closure" #(params body node captures)))

        (= tag "let")
        (do
          (when (< (len node) 3) (raise (ValueError "let needs bindings and a body.")))
          (setv bindings (get node 1))
          (when (not (and (is (type bindings) List) (= (% (len bindings) 2) 0)))
            (raise (ValueError "let bindings must be a vector of name/value pairs.")))
          (setv inner (_Slots scope))
          (for [i (range 0 (len bindings) 2)]
            (setv name (_binding-name (get bindings i)))
            (_compile-expr (get bindings (+ i 1)) inner code)
            (_emit code "bind" name)
            (.bind inner name))
          (_sequence (cut node 2 None) inner code)
          (_emit code "unbind" (// (len bindings) 2)))

        True
        (do
          (for [item node] (_compile-expr item scope code))
          (_emit code "apply" #((- (len node) 1) node)))))))

(defclass _Closure []
  (defn __init__ [self params code env fuel [name None] [form None]]
    (setv self._params params self._code code self._env env
          self._fuel fuel self._name name self.form form))

  (defn __call__ [self #* args]
    ;; A synchronous callback from host code shares the outer invocation's
    ;; fuel. Independent invocations, including on other threads, start fresh.
    (setv active (getattr _invocation "budget" None))
    (if (is-not active None)
      (_run self args)
      (_with-budget (_entry-budget self) _run self args))))

(setv _checked-wrappers [])

(defn _register-checked-wrapper [kind unwrap]
  (.append _checked-wrappers #(kind unwrap)))

(defn _as-closure [value]
  ;; Only registered exact types are unwrapped; host callables stay opaque.
  (setv kind (type value))
  (when (is kind _Closure) (return value))
  (for [[wrapper unwrap] _checked-wrappers]
    (when (is kind wrapper)
      (setv runner (unwrap value))
      (return (if (is (type runner) _Closure) runner None))))
  None)

(defn _free-bindings [code capture-limit]
  (setv names (dict (_capture-slots code capture-limit)))
  (defn visit [code]
    (for [[op operand] code]
      (cond
        (= op "capability") (.setdefault names (get operand 0) None)
        (= op "closure") (visit (get operand 1)))))
  (visit code)
  names)

(defn _source-form [node]
  (setv kind (type node))
  (cond
    (is kind Expression) (+ "(" (.join " " (map _source-form node)) ")")
    (is kind List) (+ "[" (.join " " (map _source-form node)) "]")
    (is kind String) (hy.repr (str node))
    (is kind Integer) (str (int node))
    (is kind Symbol) (str node)
    True (raise (TypeError "Cannot render an unchecked form."))))

(defn closure-source [closure [name None]]
  "Export a returned checked fn as defprog source, optionally under a given name.

  Compile (defprog make-adder [offset] (fn [x] (+ x offset))) with +
  supplied as a capability. Calling make-adder with 7 gives a live fn
  that returns 12 on input 5. Exporting that fn gives:

    (defprog exported-closure [x] (let [offset 7] (+ x offset)))

  Pass this text to read-prog and compile-prog in a fresh environment
  supplying +, and the resulting program still returns 12 on input 5.
  Only referenced lexical integers and strings are retained. Supply any
  capabilities and any stored-revision resolver separately at compile time.
  "
  (when (not (and (is (type closure) _Closure) (is closure._name None)))
    (raise (TypeError "closure-source expects a returned checked fn.")))
  (setv free (_free-bindings closure._code (len closure._env)) bindings [])
  (for [capture (sorted free)]
    (setv slot (get free capture))
    (when (is-not slot None)
      (setv value (get closure._env slot))
      (when (not (in (type value) #(int str)))
        (raise (TypeError (+ "Cannot export lexical capture: " capture))))
      (.extend bindings [capture (if (is (type value) str) (hy.repr value) (str value))])))
  (cond
    (is name None)
    (do
      (setv name "exported-closure" suffix 0)
      (while (in name free)
        (setv suffix (+ suffix 1) name (.format "exported-closure-{}" suffix))))
    (not (and (is (type name) str) (_binding-spelling name)))
    (raise (ValueError "Expected a checked program name."))
    ;; A recursive binding can also shadow the literal stored-revision form.
    (or (in name free) (= name "stored-revision"))
    (raise (ValueError (+ "Export name would shadow a reference: " name))))
  (setv body (.join " " (map _source-form (cut closure.form 2 None))))
  (when bindings
    (setv body (.format "(let [{}] {})" (.join " " bindings) body)))
  (setv source (.format "(defprog {} [{}] {})" name (.join " " closure._params) body))
  (read-prog source)
  source)

(defn start [program #* args]
  "Run a checked program to a result or a Suspension.

  Synchronous host callbacks into ordinary checked callables share fuel but
  cannot suspend, since the evaluator cannot resume a host stack frame.
  "
  (when (is-not (getattr _invocation "budget" None) None)
    (raise (RuntimeError "Cannot start during an active program invocation.")))
  (_start-process program #* args))

(defn _call-frame [closure args]
  (when (!= (len args) (len closure._params))
    (raise (TypeError (.format "Expected {} arguments, got {}."
                              (len closure._params) (len args)))))
  (setv env (list closure._env))
  (when (is-not closure._name None) (.append env closure))
  (.extend env args)
  #(closure._code 0 env closure._fuel))

(defn _take [stack count]
  (setv start (- (len stack) count) items (cut stack start None))
  (del (cut stack start None))
  items)

(defn _run [closure args [suspendable False]]
  (_evaluate _invocation.budget suspendable #((_call-frame closure args) [] [])))

(defn _evaluate [budget suspendable state]
  ;; Checked-to-checked calls use explicit return frames, not the Python stack.
  (setv [[code pc env fuel] stack callers] state)
  (while True
    (when (<= (get budget 0) 0)
      (raise (FuelExhausted "Program evaluation fuel exhausted.")))
    (setv (get budget 0) (- (get budget 0) 1)
          [op operand] (get code pc)
          pc (+ pc 1))
    (cond
      (= op "constant") (.append stack operand)
      (= op "capability") (.append stack (get operand 1))
      (= op "load") (.append stack (get env (get operand 1)))
      (= op "drop") (.pop stack)
      (= op "vector") (.append stack (_take stack operand))
      (= op "jump") (setv pc operand)
      (= op "jump-if-false") (when (not (.pop stack)) (setv pc operand))
      (= op "bind") (.append env (.pop stack))
      (= op "unbind") (when operand (del (cut env (- operand) None)))
      (= op "closure")
      (do
        (setv [params body form captures] operand
              pinned (if captures #((get env 0) #* (gfor [_ slot] captures (get env slot)))
                                   #((get env 0))))
        (.append stack (_Closure params body pinned fuel :form form)))
      (= op "apply")
      (do
        (setv arity (get operand 0)
              start (- (len stack) arity 1)
              callee (get stack start)
              actuals (cut stack (+ start 1) None)
              closure (_as-closure callee))
        (del (cut stack start None))
        (if (is-not closure None)
          (do
            (.append callers #(code pc env fuel))
            (setv [code pc env fuel] (_call-frame closure actuals)))
          (do
            (when (not (callable callee)) (raise (TypeError "Operator is not callable.")))
            (setv result (callee #* actuals))
            (when (isinstance result Need)
              (when (not suspendable)
                (raise (RuntimeError "A host capability returned Need; ordinary calls and host callbacks cannot suspend. Use start for a suspendable invocation.")))
              ;; The host call has already run and paid for its instruction.
              ;; Save the caller at the next instruction, awaiting a result.
              (return (Suspension result budget #(#(code pc env fuel) stack callers) callee)))
            (.append stack result))))
      (= op "return")
      (if callers
        (setv [code pc env fuel] (.pop callers))
        (return (.pop stack)))
      (= op "observe-bind")
      ;; Only a private diagnostic runner installs this instruction. It binds
      ;; the original value and charges exactly the same fuel as an ordinary bind.
      (do (setv value (.pop stack)) (.append env value) (operand value))
      True (raise (RuntimeError "Invalid evaluator instruction.")))))

(defn compile-prog [form caps [fuel 4096] [resolve-revision None]]
  "Check a Hy defprog form, then return a callable exposing it as .form.

  The capability mapping is snapshotted. Vectors evaluate to Python lists;
  quote returns inert Hy models. Fuel is shared by checked calls within one
  invocation. A closure called independently starts with its configured fuel.
  When a revision resolver is supplied, an unbound stored-revision in operator
  position takes a literal ID string and embeds the resolver's result.
  "
  (when (not (and (is (type fuel) int) (>= fuel 0)))
    (raise (ValueError "fuel must be a nonnegative integer.")))
  (when (not (isinstance caps Mapping))
    (raise (TypeError "caps must be a mapping from string names to values.")))
  (_check-tree form)
  (setv [name params body] (_signature form) values {})
  (for [[key value] (.items caps)]
    (when (not (and (is (type key) str) (_binding-spelling key)))
      (raise (ValueError "Each capability key must be a valid string name.")))
    (setv (get values key) value))
  (setv scope (_Slots))
  (for [binding [name #* params]] (.bind scope binding))
  (setv code (_compile-body body scope values resolve-revision)
        env #((MappingProxyType values)))
  (_Closure params code env fuel name form))
