"Wire format shared by Desktop and the project planner. Bindings select checked agents and acceptance modules."
(import hy re)
(import contextlib [contextmanager])
(import work [examples :as work-forms plan-limits :as limits])
(import list_forms [reads :as list-reads writes :as list-writes])
(import hy.models [Expression])
(import agent_forms [checked-source])
(import project_forms [literal parts read-response])
(import inference [CallBudget])

(setv plan-action (re.compile r"^\s*\(\s*run-plan(?=[\s)])")
      example '(run-plan
                 (defagent attempt [repo worker goal]
                   (let [work (fork repo)] (worker work goal)))
                 coder (goal "Repair the feature" "test_feature"))
      interface `(project-plans
        (reply ~example)
        (use "Emit the reply directly. The host binds repo. Supply the other parameters in order. Each goal names a new top-level acceptance module. (supervisor) gives the immediate calling checked agent's effective address, or None outside a nested checked call.")
        (bindings (worker coder (defagent reviewer [repo goal] (coder repo goal) repo))
                  (goal (goal "Observable acceptance criterion" "test_new_behavior")))
        (forms ~@work-forms ~@list-reads ~@list-writes (identity) (identity worker) (supervisor) (mail) (issues) (resolve! id decision)
               (defagent worker [repo goal]
                 (if (empty? (mail '(resolved _)))
                   (send! (supervisor) '(blocked "Review needed" "How should I proceed?"))
                   (revise! repo goal (mail '(resolved _))))
                 repo)
               (revise! repo goal (context (mail) (diagnose repo)))
               (revise! repo goal (issues))
               (send! (identity) '(note "Check the boundary"))
               (send! (supervisor) '(blocked "Review mail" "Need a decision"))
               (fork repo) (agent-at work 'coder) (worker work goal)
               ((agent-at work 'coder) work goal) (let [work (fork repo)] (worker work goal))
               (until (satisfies? repo goal) (revise! repo goal (diagnose repo)) (test! repo))
               (if (list? goal) (for [part goal] (coder repo part)) (coder repo goal)))))

(defn tagged [form tag] (and (isinstance form Expression) form (= (get form 0) tag)))

(defn validate-plan [form]
  (when (not (and (tagged form 'run-plan) (>= (len form) 3)))
    (raise (ValueError "Use (run-plan (defagent ...) argument ...).")))
  (checked-source (get form 1))
  (setv definition (get form 1) bindings (cut form 2 None) modules (set))
  (when (!= (len bindings) (- (len (get definition 2)) 1))
    (raise (ValueError "Bind each agent parameter after repo in declaration order.")))
  (for [arg bindings]
    (cond (= arg 'coder) None
          (tagged arg 'defagent) (checked-source arg)
          True (do (setv [contract module] (map literal (parts arg 'goal 2)))
                   (when (or (not (re.fullmatch r"test_[a-z][a-z0-9_]*" module)) (in module modules))
                     (raise (ValueError "Give each goal a distinct test_module name.")))
                   (.add modules module))))
  (when (not modules) (raise (ValueError "A project plan needs a checkable goal.")))
  form)

(defn read-plan [source]
  ;; Only this reply admits harness punctuation. The project reader still bounds strings and size.
  (validate-plan (read-response source :agents True)))

(defn reserve [kind]
  (when (is-not (.get limits) None)
    (try (.reserve (get (.get limits) kind))
         (except [err RuntimeError] (raise (ValueError f"Project plan exhausted its {kind} limit.") :from err)))))

(defn [contextmanager] plan-scope []
  ;; A nested planner consumes the same allowance as its caller.
  (setv token (.set limits (or (.get limits)
    {"calls" (CallBudget 32) "forks" (CallBudget 8) "milestones" (CallBudget 8) "steps" (CallBudget 4096)})))
  (try (yield) (finally (.reset limits token))))
