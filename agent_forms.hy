(import hy re)
(import hy.models [Expression String])
(import repo_files [read-file])
(import programs [satisfies? diagnose previous-attempt-source revise! test!])
(import releases [intern-revision! revision])

(setv grammar
  "Agent := (defagent coder [repo goal] Guard+ repo)
Guard := (until (satisfies? repo goal) Step+) | (unless (satisfies? repo goal) Step+)
Step := (revise! repo goal Evidence) | (test! repo)
Evidence := (diagnose repo) | (first-failure repo) | (examples goal) | (read-file repo \"path\") | (previous-attempt-source repo) | (context Evidence Evidence)
Each guard must contain a revise! step. unless tries once; until repeats while failing.
diagnose gives all observed failures; first-failure gives one; examples gives visible input/output cases.
previous-attempt-source gives the exact last proposal, or empty text before a proposal.
context joins two pieces of evidence. Each repair call already receives the goal, current code and grammar.")

(defn source-of [form] (.removeprefix (hy.repr form) "'"))

(defn compile-evidence [form]
  (cond
    (= form '(diagnose repo)) (fn [repo goal] (diagnose repo))
    (= form '(previous-attempt-source repo)) (fn [repo goal] (previous-attempt-source repo))
    (= form '(first-failure repo)) (fn [repo goal] (next (iter (get repo :failures)) ""))
    (= form '(examples goal)) (fn [repo goal] (str (get goal :examples)))
    (and (isinstance form Expression) (= (len form) 3) (= (cut form 0 2) '(read-file repo))
         (isinstance (get form 2) String))
      (do (defn document [repo goal]
            (setv text (read-file repo (str (get form 2))) (get repo :read-document) True)
            text)
          document)
    (and (isinstance form Expression) (= (len form) 3) (= (get form 0) 'context))
      (do (setv left (compile-evidence (get form 1)) right (compile-evidence (get form 2)))
          (fn [repo goal] (.join "\n" [(left repo goal) (right repo goal)])))
    True (raise (ValueError "Unknown evidence form."))))

(defn compile-step [form]
  (cond
    (= form '(test! repo)) (fn [repo goal] (test! repo))
    (and (isinstance form Expression) (= (len form) 4) (= (cut form 0 3) '(revise! repo goal)))
      (do (setv evidence (compile-evidence (get form 3)))
          (defn repair [repo goal]
            (when (is (get repo :failures) None) (test! repo))
            (revise! repo goal (evidence repo goal)))
          repair)
    True (raise (ValueError "Unknown coder step."))))

(defn compile-guard [form]
  (when (not (and (isinstance form Expression) (>= (len form) 3)
                  (in (get form 0) '(until unless)) (= (get form 1) '(satisfies? repo goal))))
    (raise (ValueError "Expected an until or unless guard over (satisfies? repo goal).")))
  (setv body (cut form 2 None) steps (list (map compile-step body)))
  (when (all (gfor step body (= step '(test! repo))))
    (raise (ValueError "A guard must attempt a repair.")))
  (defn run [repo goal]
    (while (not (satisfies? repo goal))
      (for [step steps] (step repo goal))
      (when (= (get form 0) 'unless) (break))))
  run)

(defn compile-agent [form]
  (when (not (and (isinstance form Expression) (>= (len form) 5)
                  (= (cut form 0 3) '(defagent coder [repo goal])) (= (get form -1) 'repo)))
    (raise (ValueError "Expected a complete (defagent coder [repo goal] ... repo) form.")))
  (setv guards (list (map compile-guard (cut form 3 -1))))
  (defn run [repo goal]
    (for [guard guards] (guard repo goal))
    repo)
  run)

(defn read-agent [source]
  (when (not (and (<= (len source) 1024) (<= (.count source "(") 48)
                  (re.fullmatch r"[a-z!?()\[\]\s-]+" (re.sub #[["[a-zA-Z0-9_./ -]+"]] "" source))))
    (raise (ValueError "Expected bare coder source in the harness grammar.")))
  (try (setv forms (list (hy.read-many source)))
       (except [error hy.errors.HySyntaxError] (raise (ValueError (str error)))))
  (when (!= (len forms) 1) (raise (ValueError "Expected one agent definition.")))
  (get forms 0))

(defn commit-agent! [store source [parent None]]
  (setv form (read-agent source))
  (compile-agent form)
  (intern-revision! store "agent/coder" ["repo" "goal"] (source-of form) parent))

(defn load-agent [store ident]
  (setv agent (revision store ident))
  (when (!= (get agent :name) "agent/coder") (raise (ValueError "Expected a coder revision.")))
  (compile-agent (get agent :form)))
