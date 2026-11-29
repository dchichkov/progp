(import hy re)
(import identity [acting current fresh-address open-issues private-mail resident resolve-issue! send-private!])
(import contextvars [ContextVar])
(import hy.models [Expression String Symbol List Keyword])
(import owners [owner-address])
(import work [document-forms examples :as work-forms goal-description queries is-work-query observe])
(import list_forms [compile-value compile-write literal-form mutations reads :as list-reads sequence-items writes :as list-writes])
(import repo_files [read-file])
(import programs [satisfies? diagnose revise! test! first-failing-goal previous-attempt-source])
(import releases [intern-revision! revision])

(defn source-of [form] (.removeprefix (hy.repr form) "'"))

(setv grammar
  (+ "Return one bare (defagent name [repo param ...] Action* Result). Preserve the supplied signature when revising an agent.
Action := (until (satisfies? repo G) Action+) | (unless (satisfies? repo G) Action+)
       | (if (list? G) Action Action) | (if (empty? V) Action Action) | (for [part G] Action+) | (coder repo G) | (worker repo V ...)
       | (revise! repo G Evidence) | (test! repo) | (evolve-coder! repo G) | (resolve! V V) | (send! Address '(note \"text\"))
Result := repo | a bound repository | (worker V V ...) | (let [name V] Action* Result)
V := a literal, a bound argument, [V ...], (issues), (mail), (mail 'Pattern), (first-failing-goal repo G), an agent call, (fork V) or (agent-at V 'coder).
(issues) lists the current actor's open private blockers. (resolve! id decision) resolves one as that actor.
A Git project supplies fork and agent-at. Agent-at loads the checked coder definition from its revision.
G is a goal value. (goal) yields the current goal. A worker is an agent supplied by the caller. A coder can call itself on a list element.
Address := (identity), (identity worker), (supervisor), a bound address or a quoted email string. (identity) is the current actor. (supervisor) yields the immediate calling checked agent's effective address, or None at the outermost call. (mail) reads the current actor's recent private deliveries; (mail 'Pattern) keeps only notices whose body matches the quoted pattern.
Worker example: (defagent worker [repo goal] (if (empty? (mail '(resolved _))) (send! (supervisor) '(blocked \"Review needed\" \"How should I proceed?\")) (revise! repo goal (mail '(resolved _)))) repo)
Evidence := (mail) | (mail 'Pattern) | (issues) | (identity) | (diagnose repo) | (first-failure repo) | (previous-attempt-source repo) | (examples G) | (read-file repo \"path\") | (context Evidence Evidence)
(previous-attempt-source repo) reads the latest repair attempt on this fork, or empty text before its first attempt.
On a coder repository, (evolve-coder! repo G) calls the current coder on the first failing benchmark goal.
unless tries once; until repeats while failing. Each repair receives the goal, current code and grammar.\nRead-only work values (or a local bound to one) can be repair evidence. Optional numeric arguments select a 1-based start and count: " (.join " " (map source-of work-forms))
     "\nList operations and writable project fork actions: " (.join " " (map source-of (+ list-reads list-writes)))))

(defmacro evolve-coder! [repo suite]
  `(until (satisfies? ~repo ~suite)
     ((agent-at ~repo 'coder) ~repo (first-failing-goal ~repo ~suite))))

(defn call? [form prefix arity]
  (and (isinstance form Expression) (= (len form) arity)
       (= (cut form 0 (len prefix)) prefix)))

(defn actor-address [] (. (.get current) address))

(defn actor-send! [recipient body]
  (send-private! (.get current) recipient body))

(defn actor-mail [#* patterns]
  (when (> (len patterns) 1)
    (raise (ValueError "Mail takes at most one pattern.")))
  (setv notices (private-mail (.get current)))
  (when (not patterns) (return notices))
  (import abstract.mail [matches?])
  (setv [pattern] patterns)
  (lfor notice notices :if (matches? pattern (get notice -1)) notice))

(defn compile-mail [form]
  (when (= form '(mail))
    (return (fn [repo env] (actor-mail))))
  (when (not (and (call? form '(mail) 2) (call? (get form 1) '(quote) 2)))
    (raise (ValueError "Expected (mail) or (mail 'pattern).")))
  (setv pattern (get form 1 1))
  (fn [repo env] (actor-mail pattern)))

(defn data-evidence [value]
  (defn public [v]
    (cond (isinstance v #(list List Expression)) (all (map public v))
          True (or (is v None) (isinstance v #(str int Symbol Keyword)))))
  (when (not (public value)) (raise (ValueError "Expected public Lisp data as evidence.")))
  (source-of (hy.as-model value)))

(defn compile-evidence [form [subject 'goal] [plan None] [step None] [scope #{}] [operand None]]
  (cond
    (and operand (literal-form form))
      (do (setv getter (operand form))
          (fn [repo goal env] (data-evidence (getter repo env))))
    (and (isinstance form Symbol) (in form scope))
      (fn [repo goal [env None]]
        (setv value (get env form))
        (cond (and (isinstance value Expression) value (in (cut value 0 1) queries))
                (do (when (in (get value 0) document-forms) (setv (get repo :read-document) True))
                    (source-of value))
              (and (or (isinstance value dict) (and (isinstance value list) value (all (gfor v value (isinstance v dict)))))
                   (is-not (goal-description value) None))
                (source-of `(goal ~(goal-description value)))
              True (data-evidence value)))
    (is-work-query form)
      (fn [repo goal [env None]]
        (when (in (get form 0) document-forms) (setv (get repo :read-document) True))
        (source-of (observe form repo :goal goal :plan plan :step step)))
    (and (isinstance form Expression) form (= (get form 0) 'mail))
      (do (setv getter (compile-mail form))
          (fn [repo goal [env None]] (source-of (hy.as-model (getter repo env)))))
    (= form '(issues)) (fn [repo goal [env None]] (source-of (hy.as-model (open-issues (.get current)))))
    (= form '(identity)) (fn [repo goal [env None]] (actor-address))
    (= form '(diagnose repo)) (fn [repo goal [env None]] (diagnose repo))
    (= form '(previous-attempt-source repo)) (fn [repo goal [env None]] (previous-attempt-source repo))
    (= form '(first-failure repo)) (fn [repo goal [env None]] (next (iter (get repo :failures)) ""))
    (= form `(examples ~subject)) (fn [repo goal [env None]] (str (get goal :examples)))
    (and (call? form '(read-file repo) 3)
         (isinstance (get form 2) String))
      (do (defn document [repo goal [env None]]
            (setv text (read-file repo (str (get form 2))) (get repo :read-document) True)
            text)
          document)
    (call? form '(context) 3)
      (do (setv left (compile-evidence (get form 1) subject plan step scope operand) right (compile-evidence (get form 2) subject plan step scope operand))
          (fn [repo goal [env None]] (.join "\n" [(left repo goal env) (right repo goal env)])))
    True (raise (ValueError "Unknown evidence form."))))

(setv active-calls (ContextVar "active_agent_calls" :default #()))

(defn supervisor-address []
  (setv stack (.get active-calls))
  (when (>= (len stack) 2) (get stack -2 1)))

(defn revise-with-evidence! [repo goal evidence]
  (when (isinstance goal list) (setv goal (first-failing-goal repo goal)))
  (satisfies? repo goal)
  (revise! repo goal (evidence goal)))

(defclass Agent []
  "A checked Articoder definition with its callable body."
  (defn __init__ [self form run address]
    (setv self.agent-form form self.run run self.address (when (is-not address None) (owner-address address))))
  (defn __call__ [self repo #* args]
    (when (!= (len args) (- (len (get self.agent-form 2)) 1))
      (raise (ValueError f"Wrong number of arguments to {(get self.agent-form 1)}.")))
    (when (not (and (isinstance repo dict) (.get repo ':history)))
      (raise (ValueError "The first agent argument must be a repository.")))
    (setv stack (.get active-calls) frame #(self (id repo) (id (get repo :history -1)) args))
    (when (any (gfor entry stack (= frame (get entry 0))))
      (raise (ValueError "Agent called again on the same revision and arguments.")))
    (setv host (or (.get current) (resident repo))
          who (if self.address (host._replace :address self.address) host)
          entry #(frame who.address)
          token (.set active-calls (+ stack #(entry))))
    (try
      (with [(acting who)] (self.run repo #* args))
      (finally (.reset active-calls token)))))

(defn compile-agent [form [address None]]
  (when (not (and (isinstance form Expression) (>= (len form) 4) (= (get form 0) 'defagent)
                  (isinstance (get form 1) Symbol) (isinstance (get form 2) List)))
    (raise (ValueError "Expected (defagent name [repo ...] ... result).")))
  (setv [_ name params] (cut form 0 3))
  (when (not (and (>= (len params) 2) (= (get params 0) 'repo)
                  (all (gfor p params (isinstance p Symbol))) (= (len params) (len (set params)))
                  (or (!= name 'coder) (= params '[repo goal]))))
    (raise (ValueError "Invalid agent parameters.")))

  (defn current-goal [repo env]
    (when (in 'goal env) (return (get env 'goal)))
    (setv goals (lfor p (cut params 1 None) :setv v (get env p)
                      :if (and (isinstance v #(dict list)) (is-not (goal-description v) None)) v))
    (cond (= (len goals) 1) (get goals 0)
          goals goals
          True (.get repo ':goal)))

  (defn block [forms scope]
    (setv steps (lfor expr forms (action expr scope)))
    (defn sequence [repo env]
      (for [step steps]
        (when (in :step repo) ((get repo :step)))
        (setv result (step repo env)))
      result)
    sequence)

  (defn action [expr scope [enclosing None]]
    (when (= expr 'repo) (return (fn [repo env] repo)))
    (when (and (isinstance expr Symbol) (in expr scope)) (return (fn [repo env] (get env expr))))
    (when (not (and (isinstance expr Expression) expr))
      (raise (ValueError "Expected a coder action.")))
    (setv [op #* args] expr)
    (defn bound [symbol] (and (isinstance symbol Symbol) (in symbol scope)))
    (defn operand [arg]
      (cond (literal-form arg) (compile-value arg operand)
            (= arg 'repo) (fn [repo env] repo)
            (bound arg) (fn [repo env] (get env arg))
            (isinstance arg List)
              (do (setv items (lfor item arg (operand item)))
                  (fn [repo env] (lfor item items (item repo env))))
            (and (call? arg '(first-failing-goal repo) 3) (bound (get arg 2)))
              (fn [repo env] (first-failing-goal repo (get env (get arg 2))))
            (isinstance arg Expression) (action arg scope expr)
            True (raise (ValueError "Expected a bound argument or a plan expression."))))
    (cond
      (in op mutations) (compile-write expr operand)
      (literal-form expr) (compile-value expr operand)
      (= expr '(goal)) (fn [repo env] (current-goal repo env))
      (is-work-query expr)
        (fn [repo env]
          (observe expr repo :goal (when (= expr '(progress)) (current-goal repo env))
                   :plan form :step (or enclosing expr)))
      (= expr '(identity)) (fn [repo env] (actor-address))
      (= expr '(supervisor)) (fn [repo env] (supervisor-address))
      (and (call? expr '(identity) 2) (bound (get args 0)))
        (do (defn worker-address [repo env]
              (setv worker (get env (get args 0)))
              (when (not (isinstance worker Agent)) (raise (ValueError "Expected an agent.")))
              (or worker.address (. (.get current) address)))
            worker-address)
      (= op 'mail) (compile-mail expr)
      (= expr '(issues)) (fn [repo env] (open-issues (.get current)))
      (call? expr '(resolve!) 3)
        (do (setv ident (operand (get args 0)) decision (operand (get args 1)))
            (fn [repo env] (resolve-issue! (.get current) (ident repo env) (decision repo env))))
      (and (= op 'send!) (= (len args) 2))
        (do (setv [to body] args
                  target (if (isinstance to String) (fn [repo env] (str to)) (operand to)))
            (when (not (or (isinstance body String) (call? body '(quote) 2)))
              (raise (ValueError "Expected a literal mail body.")))
            (setv message (if (isinstance body String) body (get body 1)))
            (fn [repo env] (actor-send! (target repo env) message)))
      (and (call? expr '(evolve-coder! repo) 3) (bound (get args 1)))
        (action (hy.macroexpand-1 expr __name__) scope)
      (and (in op '(until unless)) (>= (len args) 2)
           (call? (get args 0) '(satisfies? repo) 3))
        (do (setv subject (operand (get args 0 2)) body (cut args 1 None) step (block body scope))
            (when (all (gfor item body (= item '(test! repo))))
              (raise (ValueError "A guard must attempt a repair.")))
            (defn guard [repo env]
              (setv goal (subject repo env))
              (while (not (satisfies? repo goal))
                (setv before (get repo :history -1))
                (step repo env)
                (when (= op 'unless) (break))
                (when (is before (get repo :history -1))
                  (raise (ValueError "Repair made no revision.")))))
            guard)
      (and (= op 'if) (= (len args) 3) (call? (get args 0) '(empty?) 2))
        (do (setv value (operand (get args 0 1)) yes (action (get args 1) scope) no (action (get args 2) scope))
            (fn [repo env] ((if (not (sequence-items (value repo env))) yes no) repo env)))
      (and (= op 'if) (= (len args) 3) (call? (get args 0) '(list?) 2) (bound (get args 0 1)))
        (do (setv subject (get args 0 1) yes (action (get args 1) scope) no (action (get args 2) scope))
            (fn [repo env] ((if (isinstance (get env subject) list) yes no) repo env)))
      (and (= op 'for) (>= (len args) 2) (isinstance (get args 0) List)
           (= (len (get args 0)) 2) (bound (get args 0 1)))
        (do (setv [part subject] (get args 0))
            (when (or (not (isinstance part Symbol)) (= part 'repo) (in part scope))
              (raise (ValueError "Expected a fresh loop variable.")))
            (setv step (block (cut args 1 None) (| scope #{part})))
            (defn each [repo env]
              (setv parts (get env subject))
              (when (not (isinstance parts list)) (raise (ValueError "Expected a list of goals.")))
              (for [value parts] (step repo (| env {part value}))))
            each)
      (and (= op 'let) (>= (len args) 2) (isinstance (get args 0) List) (= (len (get args 0)) 2))
        (do (setv [var init] (get args 0))
            (when (or (not (isinstance var Symbol)) (= var 'repo))
              (raise (ValueError "Expected a local variable.")))
            (setv value (operand init) body (block (cut args 1 None) (| scope #{var})))
            (fn [repo env] (body repo (| env {var (value repo env)}))))
      (and (= op 'fork) (= (len args) 1))
        (do (setv value (operand (get args 0)))
            (defn fork [repo env]
              (setv parent (value repo env) create (and (isinstance parent dict) (.get parent ':fork)))
              (when (not (callable create)) (raise (ValueError "Expected a forkable repository.")))
              (create parent))
            fork)
      (and (= op 'agent-at) (= (len args) 2) (= (get args 1) '(quote coder)))
        (do (setv value (operand (get args 0)))
            (defn lookup [repo env]
              (setv target (value repo env))
              (when (not (isinstance target dict)) (raise (ValueError "Expected a repository.")))
              (if (in :store target) (load-agent (get target :store) (get target :history -1 :id) (. (.get current) address))
                  (do (setv definition (read-agent (read-file target "coder.arti")))
                      (setv agent (compile-agent definition (. (.get current) address)))
                      (when (!= (get definition 1) 'coder) (raise (ValueError "Expected a coder definition.")))
                      agent)))
            lookup)
      (and args (or (bound op) (= op 'coder) (call? op '(agent-at) 3)))
        (do (setv values (lfor arg args (operand arg)))
            (when (and (= op name 'coder) (>= (len args) 2)
                       (or (= (get args 1) 'goal) (isinstance (get args 1) List)))
              (raise (ValueError "Self calls must descend into a subgoal.")))
            (setv callee (cond (bound op) (operand op)
                               (!= op 'coder) (operand op)
                               (= name 'coder) (fn [repo env] compiled)
                               True (fn [repo env] (import coder [coder]) coder)))
            (defn call [repo env]
              (setv agent (callee repo env))
              (when (not (isinstance agent Agent))
                (raise (ValueError f"{op} must be an Articoder agent.")))
              (agent #* (gfor value values (value repo env))))
            call)
      (and (= expr '(test! repo)) (bound 'goal)) (fn [repo env] (test! repo (get env 'goal)))
      (and (call? expr '(revise! repo) 4) (or (bound (get args 1)) (= (get args 1) '(goal))))
        (do (setv subject (get args 1) target (operand subject)
                  evidence (compile-evidence (get args 2) subject form expr scope operand))
            (fn [repo env]
              (revise-with-evidence! repo (target repo env)
                (fn [goal] (evidence repo goal env)))))
      True (raise (ValueError "Unknown coder step."))))

  (setv names (cut params 1 None) body (block (cut form 3 None) (set names)))
  (defn run [repo #* values]
    (setv result (body repo (dict (zip names values :strict True))))
    (when (not (and (isinstance result dict) (in :history result)))
      (raise (ValueError "An agent must return a repository.")))
    result)
  (setv compiled (Agent form run address))
  compiled)

(defn read-agent [source]
  ;; Address and note strings may contain punctuation. Outside literals only the plan alphabet is valid.
  (when (not (and (<= (len source) 1024) (<= (.count source "(") 48)
                  (re.fullmatch #[[(?:[a-z_!?()'\[\]\s-]|(?<![\w-])[0-9]+(?![\w-])|(?<![\w-])"(?:[^"\\]|\\.)*")+]] source)))
    (raise (ValueError "Expected bare coder source in the harness grammar.")))
  (try (setv forms (list (hy.read-many source)))
       (except [error hy.errors.HySyntaxError] (raise (ValueError (str error)))))
  (when (!= (len forms) 1) (raise (ValueError "Expected one agent definition.")))
  (get forms 0))

(defn checked-source [form]
  "Serialize a native agent literal through the same reader and compiler used by the revision store."
  (setv source (source-of form))
  (compile-agent (read-agent source))
  source)

(defn commit-agent! [store source [parent None]]
  (setv form (read-agent source))
  (compile-agent form)
  (intern-revision! store (+ "agent/" (str (get form 1))) (list (map str (get form 2))) (source-of form) parent))

(defn load-agent [store ident [address None]]
  (setv agent (revision store ident))
  (when (not (.startswith (get agent :name) "agent/")) (raise (ValueError "Expected an agent revision.")))
  (compile-agent (get agent :form) (or address (fresh-address))))
