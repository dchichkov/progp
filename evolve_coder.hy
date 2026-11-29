(import identity [current principal resident])
(import functools [lru-cache])
(import contextlib [closing])
(import agent_forms [commit-agent! grammar load-agent source-of])
(import releases [open-store revision])
(import researcher [stored-trials search-tasks variation-policy])
(import audit [model-call disposition])
(import inference [CallBudget meter])
(import runtime [run-demo])

(defn repair-benchmark [store task invoke budget]
  "Judge one stored coder on a fresh repair, including held-out examples."
  (setv name (get task :name) contract f"Repair {name} in one call, including held-out cases."
        bench {:store store :invoke invoke})
  (defn [(lru-cache :maxsize 32)] judge [ident]
    (setv [result] (stored-trials ident [task] bench :budget budget :priced False))
    (if (and (get result "solved") (<= (get result "calls") 1)) []
        [f"{contract} Solved: {(get result "solved")}. Calls: {(get result "calls")}."]))
  {:contract contract :examples [contract] :judge judge})

(defn coder-repository [store initial suite invoke budget]
  (setv calls [])
  (defn judge [revision goal] ((get goal :judge) (get revision :id)))
  (defn edit [repo goal evidence]
    (setv parent (get repo :history -1)
          prompt (.join "\n" [(get goal :contract) "Revise the following coder. Return its complete definition." grammar (get parent :source) evidence]))
    (.reserve budget)
    (setv call (model-call invoke variation-policy prompt (. (or (.get current) (resident repo)) address) "revise-coder"))
    (setv (get call "usd") (meter call variation-policy))
    (.append calls call)
    (when (in "error" call) (raise (RuntimeError (get call "error"))))
    (try
      (setv child (commit-agent! store (get call "source") (get parent :id)))
      (except [error ValueError]
        (disposition invoke call "rejected" (str error))
        (raise)))
    (disposition invoke call "stored")
    (revision store child))
  (setv root (revision store initial))
  (when (!= (get root :name) "agent/coder") (raise (ValueError "Expected a coder revision.")))
  {:principal (principal None (getattr invoke "backend" "local")) :backend (getattr invoke "backend" None) :calls calls :store store :goal suite :history [root] :budget budget :judge judge :edit edit :base-index 0
   :label "coder " :failures None :strategy ""})

(setv evolution '(defagent evolve [repo suite] (evolve-coder! repo suite) repo))

(defn repair-loop [evidence]
  (source-of `(defagent coder [repo goal]
                (until (satisfies? repo goal) (revise! repo goal ~evidence))
                repo)))

(defn experiment [store invoke]
  (setv budget (CallBudget 32)
        suite (lfor task search-tasks (repair-benchmark store task invoke budget))
        initial (commit-agent! store (repair-loop '(examples goal)))
        repo (coder-repository store initial suite invoke budget)
        plan (commit-agent! store (source-of evolution)))
  ((load-agent store plan) repo suite))

(defn fixture [policy prompt]
  ;; Each simulated repairer needs a counterexample; median needs the full diagnosis.
  (if (= policy variation-policy)
    (repair-loop (if (.startswith prompt "Repair clamp") '(first-failure repo) '(diagnose repo)))
    (cond
      (in "clamp(" prompt) "(min upper (max lower value))"
      (>= (.count prompt "median(") 2) "(max (min left middle) (min (max left middle) right))"
      (in "Clamp value" prompt) "value"
      True "left")))

(defn demo [invoke]
  (with [store (closing (open-store "articoder.sqlite3"))]
    (setv repo (experiment store invoke))
    (for [item (get repo :history)] (print (get item :id) (get item :source)))))

(when (= __name__ "__main__")
  (run-demo demo "Let a stored coder revise itself against a repair suite" fixture :allow-subscription True))
