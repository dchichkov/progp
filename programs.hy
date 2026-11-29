(import hashlib hy re)
(import hy.models [Symbol Expression List])
(import subprocess)
(import identity [principal])
(import work [remaining-repairs repair-attempts])
(import repo_files [snapshot project-root])
(import prog_eval [_max-source read-form])

(setv clamp-goal
  {:name "clamp" :contract "Clamp value to the inclusive interval [lower, upper], where lower <= upper."
   :params '[value lower upper]
   :initial '(max lower value)
   :examples [[[-2 0 5] 0] [[3 0 5] 3] [[9 0 5] 5]
              [[-9 -7 -2] -7] [[-2 -7 -2] -2] [[8 4 4] 4]]})

(defn read-revision [source [params None] [lifecycle False]]
  (try
    (when (> (len source) _max-source)
      (raise (ValueError f"Source exceeds the {_max-source}-character limit.")))
    (when (or (> (.count source "(") 32)
              (not (re.fullmatch (if lifecycle r"[a-z()\[\]'!\s]+" r"[a-z()\s]+") source)))
      (raise (ValueError "Expected a small, bare Hy expression.")))
    (setv form (read-form (str source)))
    (when (is-not params None) (compile-form form params lifecycle))
    {:source source :form form}
    (except [error [ValueError hy.errors.HySyntaxError]]
      {:source source :error (str error)})))

(defn repository [propose goal [root project-root] * [actor None]]
  (setv form (get goal :initial))
  {:principal (or actor (principal))
   :snapshot (try (snapshot root) (except [[FileNotFoundError subprocess.CalledProcessError]] None))
   :propose propose :history [{:form form :source (.removeprefix (hy.repr form) "'")}]
   :goal goal :failures None :base-index 0 :label "" :strategy ""})

(setv operators {'min min 'max max})

(defn compile-form [form params [lifecycle False] [inspect-only False]]
  (setv names (set params))
  (defn walk [node scope]
    (when (isinstance node Symbol)
      (cond
        (in node scope) (return (fn [bindings context] (get bindings node)))
        (and lifecycle (= node 'self)) (return (fn [bindings context] (get context :self)))
        True (raise (ValueError f"Unknown symbol {node}"))))
    (when (not (and (isinstance node Expression) node (isinstance (get node 0) Symbol)))
      (raise (ValueError "Expected a program form.")))
    (setv [op #* args] node)
    (when (and (in op operators) (= (len args) 2))
      (setv left (walk (get args 0) scope) right (walk (get args 1) scope))
      (defn combine [bindings context]
        (setv values [(left bindings context) (right bindings context)])
        (when (not (all (gfor value values (is (type value) int))))
          (raise (ValueError "min and max require integers.")))
        ((get operators op) #* values))
      (return combine))
    (when lifecycle
      (cond
        (and (= op 'do) args)
          (do (setv steps (lfor arg args (walk arg scope)))
              (defn sequence [bindings context]
                (for [step steps] (setv result (step bindings context)))
                result)
              (return sequence))
        (and (= op 'let) (= (len args) 2) (isinstance (get args 0) List)
             (= (len (get args 0)) 2) (isinstance (get args 0 0) Symbol))
          (do (setv [name expr] (get args 0)
                    value (walk expr scope) body (walk (get args 1) (| scope #{name})))
              (return (fn [bindings context] (body (| bindings {name (value bindings context)}) context))))
        (and (= (len args) 1)
             (or (in op '(source parent evidence)) (and (not inspect-only) (in op '(ci! deploy!)))))
          (do (setv target (walk (get args 0) scope))
              (return (fn [bindings context] ((get context op) (target bindings context)))))
        (and (= op 'diff) (= (len args) 2))
          (do (setv before (walk (get args 0) scope) after (walk (get args 1) scope))
              (return (fn [bindings context] ((get context op) (before bindings context) (after bindings context)))))
        (and (not inspect-only) (= op 'revise!) (= (len args) 2))
          (do (setv [target-expr quoted] args target (walk target-expr scope))
              (when (not (and (isinstance quoted Expression) (= (len quoted) 2) (= (get quoted 0) 'quote)))
                (raise (ValueError "revise! needs a revision and a quoted program.")))
              (setv child (get quoted 1))
              (walk child names)
              (return (fn [bindings context] ((get context op) (target bindings context) child))))))
    (raise (ValueError f"Unknown operation or wrong arity: {op}")))
  (walk form names))

(defn interpret [form bindings]
  ((compile-form form bindings) bindings None))

(defn evaluate [revision goal [context None]]
  (when (in :error revision) (return [(get revision :error)]))
  (setv failures [])
  (try
    (setv params (get goal :params) run (compile-form (get revision :form) params (is-not context None)))
    (for [[args expected] (get goal :examples)]
      (setv actual (run (dict (zip params args)) context))
      (when (!= actual expected)
        (.append failures f"{(get goal :name)}{(tuple args)} returned {actual}, expected {expected}")))
    failures
    (except [error ValueError] [(str error)])))

(defn failures-for [repo goal]
  (when (in :step repo) ((get repo :step)))
  (cond
    (isinstance goal list) (lfor part goal failure (failures-for repo part) failure)
    (in :judge repo) ((get repo :judge) (get repo :history -1) goal)
    (!= (get goal :params) (get repo :goal :params))
      (raise (ValueError "Subgoals must share the program signature."))
    True (evaluate (get repo :history -1) goal)))

(defn checked? [repo goal]
  (and (is-not (.get repo ':failures) None)
       (= goal (.get repo ':checked-goal))
       (is (get repo :history -1) (.get repo ':checked-revision))))

(defn first-failing-goal [repo goals]
  "Return the first failing leaf, left to right, from a goal or a nested suite."
  (defn leaves [goal]
    (if (isinstance goal list)
      (for [part goal leaf (leaves part)] (yield leaf))
      (yield goal)))
  (for [goal (leaves goals)]
    (when (if (checked? repo goal) (get repo :failures) (failures-for repo goal))
      (return goal)))
  (raise (ValueError "The suite has no failing goal.")))

(defn test! [repo [goal None]]
  (when (is goal None) (setv goal (get repo :goal)))
  (setv history (get repo :history)
        revision (get history -1)
        failures (failures-for repo goal)
        (get repo :checked-goal) goal
        (get repo :checked-revision) revision
        (get repo :failures) failures
        source (get revision :source)
        digest (cut (.hexdigest (hashlib.sha256 (.encode source))) 0 12)
        total (len (if (isinstance goal list) goal (get goal :examples)))
        status (if failures "FAIL" f"PASS ({total}/{total})")
        label (get repo :label))
  (print f"{label}r{(- (len history) 1)} {digest}  {source}  {status}" :flush True)
  (for [failure failures] (print f"{label}  {failure}" :flush True)))

(defn satisfies? [repo goal]
  (when (not (checked? repo goal)) (test! repo goal))
  (not (get repo :failures)))

(defn diagnose [repo] (.join "\n" (get repo :failures)))

(defn previous-attempt-source [repo]
  (setv attempts (repair-attempts repo))
  (if attempts (get attempts -1 :source) ""))

(defclass RepairLimit [RuntimeError])

(defn propose-body [repo goal diagnosis]
  (setv source (next (gfor revision (reversed (get repo :history))
                           :if (in :form revision) (get revision :source)))
        names (.join " | " (map str (get goal :params)))
        prompt (.join "\n" [f"Repair the function body for this goal: {(get goal :contract)}"
                            "Reply with one bare form using this grammar:"
                            f"expr := {names} | (min expr expr) | (max expr expr)"
                            f"Current Hy expression: {source}" diagnosis
                            (get repo :strategy)])
        candidate ((get repo :propose) prompt))
  (if (isinstance candidate str) (read-revision candidate (get goal :params)) candidate))

(defn revise! [repo goal diagnosis]
  (setv history (get repo :history))
  (when (= (remaining-repairs repo) 0)
    (raise (RepairLimit "Repair limit reached after three proposals.")))
  ;; Checked plans pass a leaf explicitly; direct callers can also pass a suite.
  (setv target (if (isinstance goal list) (first-failing-goal repo goal) goal))
  (.append history ((.get repo ':edit propose-body) repo target diagnosis))
  (setv (get repo :failures) None))
