"Wire format shared by Desktop and the project planner. Bindings select checked workers and acceptance modules."
(import hy re)
(import contextlib [ExitStack contextmanager])
(import work [examples :as work-forms plan-limits :as limits])
(import list_forms [reads :as list-reads writes :as list-writes])
(import hy.models [Expression List Symbol])
(import agent_forms [actor-address actor-mail actor-send! checked-source data-evidence revise-with-evidence! source-of supervisor-address])
(import project_forms [literal parts read-response])
(import inference [CallBudget])
(import run_budget [InsufficientTokens active allocate remaining-seconds time-limit used-tokens])

(setv search-forks 128
      plan-action (re.compile r"^\s*\(\s*(?:(reply|search-reply)\s*\(\s*)?run-plan(?=[\s)])")
      example '(run-plan
                 (defagent attempt [repo worker goal]
                   (let [work (fork repo)] (worker work goal)))
                 coder (goal "Repair the feature" "test_feature"))
      search-example '(run-plan
                        (defprog search [repo worker goal]
                          (best (pmap (fn [p] (worker p goal)) (fork repo 2))
                                (fn [p] (if (satisfies? p goal) 1 0))))
                        coder (goal "Repair the feature" "test_feature"))
      interface `(project-plans
        (reply ~example)
        (search-reply ~search-example)
        (holes (fill-hole template "name" expression) "Fill exactly one unquoted (hole \"name\") in the run-plan definition before checking it.")
        (search "A checked defprog can call bound workers and lexical functions. (fork repo) returns one project; (fork repo n) returns n independent projects. (pmap fn projects) preserves input order. (best projects score) returns the first highest-scoring project. (tie-break score cost) returns a rank function: None rejects a candidate, otherwise higher scores win and lower costs break ties. (changed-files base candidate) lists paths that differ between the pinned Git trees, including mode and type changes. Return one project, not the list or its score. (version repo) returns the pinned Git commit ID. (history repo) returns the pinned commit and every ancestor reachable through any parent, each commit ID once. Both are read-only and independent of the current checkout. (remaining-tokens) returns the current scope's unspent, unreserved token count, or None if there is no token limit. (used-tokens) returns settled token charges in the current scope, including descendant charges but excluding outstanding reservations, or None outside a run budget. (remaining-seconds) returns the current scope's remaining wall time, None if there is no deadline, or zero at or after expiry. This observation does not enforce the deadline. Use (= a b) to compare two values. (with-tokens n thunk) reserves positive integer tokens, returns the zero-argument thunk's result and refunds unused tokens. (with-budget n seconds thunk) also caps the deadline at the earlier of the parent deadline and the positive integer seconds given; None inherits it. Both accept a final zero-argument fallback in the caller scope if the reservation is denied. Errors from an admitted thunk propagate. The host checks acceptance and regressions again before publishing.")
        (development "(develop program judge edit fuel) returns the program only when (judge program) returns None. Every other result is evidence for (edit program evidence) if edit fuel remains. The last candidate is still judged; rejection with no edits left raises Edit budget exhausted. To use a goal-checking worker as edit, return None from judge on success and the goal on failure.")
        (use "Emit a bare run-plan or its reply or search-reply wrapper. The host binds repo. Pass the other arguments in order. Each goal names a new top-level acceptance module.")
        (checked-effects "(identity) gives the actor's address. (supervisor) gives the immediate checked caller's effective address, or None at the root. (send! recipient body) sends private mail. Quote structured bodies. (mail) reads the actor's mail. (mail 'pattern) filters by body. (revise! repo goal evidence) revises using public Lisp data. Return repo after the effects.")
        (bindings (worker coder (defagent reviewer [repo goal] (coder repo goal) repo)
                                (defprog keep [repo goal] repo))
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
               (version repo) (history repo)
               (tie-break (fn [p] (if (satisfies? p goal) 1 None))
                          (fn [p] (len (changed-files repo p))))
               (fork repo) (agent-at work 'coder) (worker work goal)
               ((agent-at work 'coder) work goal) (let [work (fork repo)] (worker work goal))
               (until (satisfies? repo goal) (revise! repo goal (diagnose repo)) (test! repo))
               (if (list? goal) (for [part goal] (coder repo part)) (coder repo goal)))))

(defn tagged [form tag] (and (isinstance form Expression) form (= (get form 0) tag)))

(defn project-caps [[require-project (fn [repo] repo)]]
  (import prog_library [default-develop library])
  (import prog_search [best pmap])
  (import programs [satisfies?])
  (defn fork [repo #* counts]
    (setv repo (require-project repo)
          create (and (isinstance repo dict) (.get repo ':fork)))
    (when (not (callable create))
      (raise (ValueError "Expected a forkable project.")))
    (when (not counts) (return (create repo)))
    (setv n (get counts 0))
    (when (not (and (= (len counts) 1) (isinstance n int)
                    (not (isinstance n bool)) (<= 1 n search-forks)))
      (raise (ValueError f"Expected a fork count from 1 to {search-forks}.")))
    (lfor _ (range n) (create repo)))
  (defn pinned [repo]
    (get (require-project repo) :snapshot))
  (defn version [repo]
    (get (pinned repo) :commit))
  (defn history [repo]
    (setv tree (pinned repo))
    (import git_publish [git])
    (.splitlines (git (get tree :root) "rev-list" (get tree :commit))))
  (defn tree-entries [tree]
    (import os [fsdecode])
    (import subprocess [check-output])
    (setv entries {}
          raw (check-output ["git" "-C" (get tree :root) "ls-tree"
                             "-r" "-z" "--full-tree" (get tree :commit)]))
    (for [entry (.split raw b"\x00")]
      (when entry
        (setv [metadata _ path] (.partition entry b"\t")
              (get entries (fsdecode path)) metadata)))
    entries)
  (defn changed-files [base candidate]
    (setv base-tree (pinned base) candidate-tree (pinned candidate)
          before (tree-entries base-tree) after (tree-entries candidate-tree))
    (lfor path (sorted (| (.keys before) (.keys after)))
          :if (!= (.get before path) (.get after path)) path))
  (defn remaining-tokens []
    (setv budget (.get active))
    (when (is-not budget None)
      (.get (.snapshot budget) "tokens-left")))
  (defn scoped-budget [tokens seconds thunk fallback]
    (with [scope (ExitStack)]
      (try
        (.enter-context scope (allocate tokens :seconds seconds))
        (except [InsufficientTokens]
          (when (is fallback None) (raise))
          (return (fallback))))
      (thunk)))
  (defn with-budget [tokens seconds thunk [fallback None]]
    (scoped-budget tokens seconds thunk fallback))
  (defn with-tokens [n thunk [fallback None]]
    (scoped-budget n None thunk fallback))
  (defn revise-project! [repo goal evidence]
    (revise-with-evidence! (require-project repo) goal
      (fn [_] (data-evidence evidence))))
  {"fork" fork "pmap" pmap "best" best "develop" (default-develop)
   "identity" actor-address "supervisor" supervisor-address
   "send!" actor-send! "mail" actor-mail "revise!" revise-project!
   "remaining-tokens" remaining-tokens "used-tokens" used-tokens "with-tokens" with-tokens "with-budget" with-budget
   "remaining-seconds" remaining-seconds
   "=" (fn [a b] (= a b))
   "tie-break" (library "tie-break") "len" len "changed-files" changed-files
   "version" version "history" history
   "satisfies?" (fn [repo goal] (satisfies? (require-project repo) goal))})

(defn check-program [form [planner False]]
  (import prog_eval [compile-prog])
  (when (not (and (>= (len form) 4) (isinstance (get form 1) Symbol)
                  (isinstance (get form 2) List) (get form 2)
                  (or (not planner) (= (get form 2 0) 'repo))))
    (raise (ValueError "A project defprog needs a repository as its first parameter.")))
  (compile-prog form (project-caps)))

(defn _expand-plan-hole [form]
  (when (not (and (tagged form 'run-plan) (> (len form) 1) (tagged (get form 1) 'fill-hole)))
    (return form))
  (setv [template name replacement] (parts (get form 1) 'fill-hole 3))
  (literal name)
  (when (not (or (tagged template 'defprog) (tagged template 'defagent)))
    (raise (ValueError "fill-hole needs a plan definition as its template.")))
  (when (not (and (isinstance replacement Expression) replacement))
    (raise (ValueError "fill-hole needs one nonempty replacement expression.")))
  (setv target `(hole ~name) matches 0)
  (defn fill [node]
    (nonlocal matches)
    (cond (tagged node 'quote) node
          (= node target) (do (+= matches 1) replacement)
          (isinstance node #(Expression List)) ((type node) (map fill node))
          True node))
  (setv definition (fill template))
  (when (!= matches 1)
    (raise (ValueError f"Expected exactly one unquoted hole named {name}; found {matches}.")))
  (import prog_eval [read-form])
  (read-form (source-of (Expression [(get form 0) definition #* (cut form 2 None)]))))

(defn validate-plan [form]
  (setv form (_expand-plan-hole form))
  (when (not (and (tagged form 'run-plan) (>= (len form) 3)))
    (raise (ValueError "Use (run-plan (defagent ...) argument ...) or (run-plan (defprog ...) argument ...).")))
  (if (tagged (get form 1) 'defprog)
    (check-program (get form 1) True)
    (checked-source (get form 1)))
  (setv definition (get form 1) bindings (cut form 2 None) modules (set))
  (when (!= (len bindings) (- (len (get definition 2)) 1))
    (raise (ValueError "Bind each agent parameter after repo in declaration order.")))
  (for [arg bindings]
    (cond (= arg 'coder) None
          (tagged arg 'defagent) (checked-source arg)
          (tagged arg 'defprog) (check-program arg)
          True (do (setv [contract module] (map literal (parts arg 'goal 2)))
                   (when (or (not (re.fullmatch r"test_[a-z][a-z0-9_]*" module)) (in module modules))
                     (raise (ValueError "Give each goal a distinct test_module name.")))
                   (.add modules module))))
  (when (not modules) (raise (ValueError "A project plan needs a checkable goal.")))
  form)

(defn read-plan [source]
  (setv head (.match plan-action source))
  (when (and head (.group head 1))
    (import prog_eval [read-form])
    (setv [inner] (parts (read-form source) (Symbol (.group head 1)) 1)
          source (source-of inner)))
  (setv form (try (read-response source :agents True)
    (except [ValueError]
      (import prog_eval [read-form])
      (setv candidate (_expand-plan-hole (read-form source)))
      (when (not (and (tagged candidate 'run-plan)
                      (any (gfor item (cut candidate 1 None) (tagged item 'defprog)))))
        (raise (ValueError "Extended plan syntax requires a defprog definition.")))
      candidate)))
  (validate-plan form))

(defn reserve [kind]
  (time-limit)
  (when (is-not (.get limits) None)
    (try (.reserve (get (.get limits) kind))
         (except [err RuntimeError] (raise (ValueError f"Project plan exhausted its {kind} limit.") :from err)))))

(defn [contextmanager] plan-scope [[fork-limit 8]]
  ;; A nested planner consumes the same allowance as its caller.
  (setv token (.set limits (or (.get limits)
    ;; One initial working fork plus a full search batch. Model calls and CI milestones keep their own limits.
    {"calls" (CallBudget 32) "forks" (CallBudget fork-limit)
     "milestones" (CallBudget 8) "steps" (CallBudget 4096)})))
  (try (yield) (finally (.reset limits token))))
