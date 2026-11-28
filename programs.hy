(import hashlib hy re)
(import hy.models [Symbol Expression List])
(import subprocess)
(import repo_files [snapshot project-root])

(setv clamp-goal
  {:name "clamp" :contract "Clamp value to the inclusive interval [lower, upper], where lower <= upper."
   :params '[value lower upper]
   :initial '(max lower value)
   :examples [[[-2 0 5] 0] [[3 0 5] 3] [[9 0 5] 5]
              [[-9 -7 -2] -7] [[-2 -7 -2] -2] [[8 4 4] 4]]})

(defn read-revision [source [params None] [lifecycle False]]
  (try
    (when (or (> (len source) 512) (> (.count source "(") 32)
              (not (re.fullmatch (if lifecycle r"[a-z()\[\]'!\s]+" r"[a-z()\s]+") source)))
      (raise (ValueError "Expected a small, bare Hy expression.")))
    (setv forms (list (hy.read-many source)))
    (when (!= (len forms) 1) (raise (ValueError "Expected one form.")))
    (setv form (get forms 0))
    (when (is-not params None) (compile-form form params lifecycle))
    {:source source :form form}
    (except [error [ValueError hy.errors.HySyntaxError]]
      {:source source :error (str error)})))

(defn repository [propose goal [root project-root]]
  (setv form (get goal :initial))
  {:snapshot (try (snapshot root) (except [[FileNotFoundError subprocess.CalledProcessError]] None))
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

(defn test! [repo]
  (setv history (get repo :history)
        revision (get history -1)
        failures (evaluate revision (get repo :goal))
        (get repo :failures) failures
        source (get revision :source)
        digest (cut (.hexdigest (hashlib.sha256 (.encode source))) 0 12)
        total (len (get (get repo :goal) :examples))
        status (if failures "FAIL" f"PASS ({total}/{total})"))
  (setv label (get repo :label))
  (print f"{label}r{(- (len history) 1)} {digest}  {source}  {status}" :flush True)
  (for [failure failures] (print f"{label}  {failure}" :flush True)))

(defn satisfies? [repo goal]
  (when (!= goal (get repo :goal)) (raise (ValueError "Repository has a different goal.")))
  (when (is (get repo :failures) None) (test! repo))
  (not (get repo :failures)))

(defn diagnose [repo] (.join "\n" (get repo :failures)))

(defn previous-attempt-source [repo]
  (setv history (get repo :history))
  (if (> (- (len history) 1) (get repo :base-index))
      (get history -1 :source)
      ""))

(defclass RepairLimit [RuntimeError])

(defn revise! [repo goal diagnosis]
  (setv history (get repo :history))
  (when (> (- (len history) (get repo :base-index)) 3)
    (raise (RepairLimit "Repair limit reached after three proposals.")))
  (setv source (next (gfor attempt (reversed history)
                            :if (not (in :error attempt))
                            (get attempt :source)))
        names (.join " | " (map str (get goal :params)))
        prompt (.join "\n" [f"Repair the function body for this goal: {(get goal :contract)}"
                            "Reply with one bare form using this grammar:"
                            f"expr := {names} | (min expr expr) | (max expr expr)"
                            f"Current Hy expression: {source}" diagnosis
                            (get repo :strategy)])
        candidate ((get repo :propose) prompt))
  (.append history (if (isinstance candidate str)
                     (read-revision candidate (get goal :params))
                     candidate))
  (setv (get repo :failures) None))
