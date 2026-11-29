"Lisp views of the current work. Keep the repository, evaluator and accounting as the sources of truth."
(import re)
(import run_budget [active :as run-allowance])
(import coder_context [usage :as observed-usage])
(import contextvars [ContextVar])
(import hy.models [Expression Integer])
(import repo_files [read-file])

(setv queries '((todo) (guidelines) (plan) (step) (goal) (budget) (cost) (progress))
      plan-limits (ContextVar "project_plan_limits" :default None))

(setv documents {'todo "TODO.md" 'guidelines "GUIDELINES.md"}
      document-forms (tuple documents)
      examples (+ queries '((todo 1 3) (guidelines 1 10))))

(defn is-work-query [form]
  (or (in form queries)
      (and (isinstance form Expression) (= (len form) 3) (in (get form 0) document-forms)
           (all (gfor n (cut form 1 None) (isinstance n Integer)))
           (>= (get form 1) 1) (<= 1 (get form 2) 80))))

(defn page [values form]
  (if (= (len form) 1) values
      (cut values (- (get form 1) 1) (+ (- (get form 1) 1) (get form 2)))))

(defn todo-spans [lines]
  "Associate each visible entry with its half-open source lines. Keep headings and spacing outside."
  (setv spans [] start 0 head 'note fence None first-line "")
  (defn finish [end]
    (setv lo start hi end)
    (while (and (< lo hi) (not (.strip (get lines lo)))) (+= lo 1))
    (while (and (> hi lo) (not (.strip (get lines (- hi 1))))) (-= hi 1))
    (when (< lo hi)
      (setv chunk (cut lines lo hi))
      (when (!= head 'note) (setv (get chunk 0) first-line))
      (setv body (.strip (.join "\n" chunk)))
      (when body (.append spans #(lo hi (hy.as-model (if (= head 'note) `(note ~body) `(item ~head ~body))))))))
  (for [[i line] (enumerate lines)]
    (setv marker (re.match r"^ {0,3}(`{3,}|~{3,})" line)
          item (and (not fence) (re.match r"^(?:[-*+]|[0-9]+[.)])[ \t]+(?:\[([ xX])\][ \t]+)?(.*)$" line)))
    (cond (and (not fence) (re.match r"^#{1,6}[ \t]+" line))
            (do (finish i) (setv start (+ i 1) head 'note))
          item (do (finish i) (setv start i head (if (in (.group item 1) ["x" "X"]) 'done 'open)
                                    first-line (.group item 2))))
    (when marker
      (cond (not fence) (setv fence (.group marker 1))
            (and (.startswith (.strip line) fence) (= (set (.strip line)) (set fence))) (setv fence None))))
  (finish (len lines))
  spans)

(defn todo-items [text] (lfor [_ _ item] (todo-spans (.splitlines text)) item))

(defn document-view [form text]
  (hy.as-model
    (if (= (get form 0) 'todo) `(todo ~@(page (todo-items (or text "")) form))
        `(guidelines ~(if (or (is text None) (= (len form) 1)) text
                         (.join "" (page (.splitlines text True) form)))))))

(defn document [repo path]
  (setv tree (.get repo ':snapshot))
  (when (and tree (in path (get tree :entries))) (read-file repo path)))

(defn goal-description [goal]
  ;; Only expose public contracts. Held-out cases and host predicates stay with the evaluator.
  (cond (isinstance goal dict) (.get goal ':contract)
        (isinstance goal list)
          (do (setv contracts (lfor item goal (goal-description item)))
              (when (not (in None contracts)) contracts))
        (isinstance goal str) (str goal)
        True None))

(defn repair-attempts [repo]
  (lfor rev (cut (get repo :history) (+ 1 (get repo :base-index)) None)
        :if (not (in :work-edit rev)) rev))

(defn remaining-repairs [repo]
  (max 0 (- 3 (len (repair-attempts repo)))))

(defn budget-summary [repo]
  (setv report (.get repo ':report {}) data (dict (.get report "budget" {})))
  (when (.get run-allowance) (.update data (.snapshot (.get run-allowance))))
  (for [key [:context-tokens :confirm-tokens] :if (in key repo)]
    (setv (get data key.name) (get repo key)))
  (when (and (in :history repo) (in :base-index repo))
    (setv (get data "repairs-left") (remaining-repairs repo)))
  (when (.get repo ':budget) (setv (get data "calls-left") (.remaining (get repo :budget))))
  (for [[kind counter] (.items (or (.get plan-limits) {}))]
    (setv (get data (+ "plan-" kind "-left")) (.remaining counter)))
  data)

(setv cost-fields ["calls" "input-tokens" "output-tokens" "cached-input-tokens"
                   "uncached-input-tokens" "total-tokens" "estimated-usd"])

(defn known-sum [values]
  (when (not (in None values)) (sum values)))

(defn cost-summary [repo]
  (setv report (.get repo ':report {}) calls (.get report "requests" (.get repo ':calls)))
  (when (is calls None)
    (return (| (dict.fromkeys cost-fields) {"estimated-usd" (.get report "estimated_usd")})))
  (setv usages (lfor c calls (observed-usage c)))
  (defn tokens [field] (known-sum (lfor usage usages (get usage field))))
  (setv input (tokens "input") output (tokens "output") cached (tokens "cached_input")
        local {"calls" (len calls) "input-tokens" input "output-tokens" output
               "cached-input-tokens" cached
               "uncached-input-tokens" (when (not (in None [input cached])) (- input cached))
               "total-tokens" (known-sum [input output])
               "estimated-usd" (when (!= (.get report "backend" (.get repo ':backend)) "subscription")
                                 (known-sum (lfor c calls (.get c "estimated_usd" (.get c "usd")))))}
        children (lfor c (.get report "children" []) (.get c "cost" {"estimated-usd" (.get c "estimated_usd")})))
  ;; Each stored child summary already includes its descendants.
  (defn child-value [child field]
    (if (and (= field "total-tokens") (not (in field child)))
        (known-sum [(.get child "input-tokens") (.get child "output-tokens")])
        (.get child field)))
  (dfor k cost-fields k (known-sum [(get local k) #* (gfor c children (child-value c k))])))

(defn progress-fields [actor goal status step]
  #(`(actor ~actor) `(goal ~(goal-description goal)) `(status ~status) `(step ~step)))

(defn observe [form repo * [goal None] [plan None] [step None]]
  (setv report (.get repo ':report {}))
  (hy.as-model
    (cond
      (= form '(progress))
        (do (import identity [current])
            (setv who (.get current)
                  actor (if (is-not who None) who.address
                            (or (.get report "identity") (getattr (.get repo ':principal) "address" None)))
                  fields (progress-fields actor
                           (if (is-not goal None) goal (.get report "goal" (.get repo ':goal)))
                           (.get report "status")
                           (if (is-not step None) step (.get report "step")))
                  children (lfor child (.get report "children" [])
                             `(child ~@(progress-fields (.get child "identity") (.get child "goal")
                                                         (.get child "status") (.get child "step")))))
            `(progress ~@fields ~@children))
      (and (is-work-query form) (in (get form 0) document-forms))
        (document-view form (document repo (get documents (get form 0))))
      (= form '(goal)) `(goal ~(goal-description (if (is-not goal None) goal (.get report "goal" (.get repo ':goal)))))
      (= form '(step)) `(step ~(or step (if (in (.get report "status") ["passed" "failed"]) (get report "status")
                                              (.get report "step" (.get report "status")))))
      (= form '(plan))
        (do (setv value (or plan (.get repo ':submission)))
            (when (and (is value None) (.get report "plan"))
              (import plan_submission [read-plan])
              (setv value (read-plan (get report "plan"))))
            (when (and (is value None) (.get report "milestone"))
              (setv m (get report "milestone") value `(milestone ~(.get m "claim") ~(.get m "files" []) ~(.get m "next_goal"))))
            `(plan ~value))
      (in form '((budget) (cost)))
        (do (setv values (if (= form '(budget)) (budget-summary repo) (cost-summary repo)))
            `(~(get form 0) ~@(gfor [k v] (.items values) `(~(hy.models.Symbol k) ~v))))
      True (raise (ValueError "Unknown work query.")))))
