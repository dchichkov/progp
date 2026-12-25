"General data operations used by checked program-processing strategies."
(import operator)
(import functools [cache])
(import pathlib [Path])
(import hy.models [Expression List Symbol])
(import prog_eval [compile-prog read-form read-prog])
(import prog_search [attempt best pmap top-k])

(setv root (.resolve (. (Path __file__) parent)))

(defn exhausted [evidence]
  (raise (ValueError f"Edit budget exhausted: {evidence}")))

(defn distinct [items]
  (setv seen [] keys (set))
  (for [item items]
    (setv key (getattr item "id" item))
    (when (not (in key keys))
      (.add keys key)
      (.append seen item)))
  seen)

(defn _fallback-supervisor []
  (import proc)
  (proc.fallback-supervisor))

(setv data {"fallback-supervisor" _fallback-supervisor "str" str "subset?" (fn [items available] (.issubset (set items) available)) "+" operator.add "-" operator.sub "*" operator.mul "=" operator.eq "<" operator.lt
             "min" min "max" max "nil?" (fn [x] (is x None)) "positive?" (fn [x] (> x 0))
             "dec" (fn [x] (- x 1)) "get" operator.getitem "len" len
             "out-of-fuel" exhausted "map" (fn [f xs] (list (map f xs)))
             "filter" (fn [f xs] (list (filter f xs))) "rest" (fn [xs] (cut xs 1 None))
             "cons" (fn [x xs] [x #* xs]) "distinct" distinct "pmap" pmap "best" best "top-k" top-k "attempt" attempt
             "expr" (fn [#* xs] (hy.as-model (Expression xs))) "symbol" Symbol})

(defn library [name [caps None]]
  "Load a checked strategy shipped with this harness. Callers select additional capabilities."
  (when (in name ["retrieve" "rank-page" "select-retriever" "accept-retriever"])
    (import prog_eval [Need])
    (import progp_retrieval [compile-program])
    (return (compile-program name (| {"request" Need} (or caps {})))))
  (when (not (in name ["develop" "search" "discover" "evolve-project" "integrate" "recall" "tie-break" "reviewed" "project-review" "usage-review" "study-review" "retry-supervisor" "fallback-supervisor"]))
    (raise (ValueError "Unknown program library entry.")))
  (when (and (= name "usage-review") (in "usage-receipts" (or caps {})))
    ;; Adapt the original actor-scoped capabilities without changing their signatures.
    (setv receipts (get caps "usage-receipts")
          prior (get caps "prior-usage-finding")
          post (get caps "post-usage-finding!")
          caps (| {"usage-evidence" (fn [] (receipts "edit" "returned" "rejected"))
                   "prior-review-finding" (fn [_ count] (prior count))
                   "post-review-finding!" (fn [_ count] (post count))}
                  caps)))
  (compile-prog (read-prog (.read-text (/ root (+ name ".arti")))) (| data (or caps {}))))

(defn [cache] default-develop []
  "Share the default checked developer without changing library's caller bindings."
  (library "develop"))

(defn usage-review-bindings [journal board actor reviewer topic]
  "Pin receipt reads and count-only findings to one actor and topic."
  (import json)
  (import agent_forms [source-of])
  (import audit [matching-project-activity])
  (import mail_store [member? send! topic-event])
  (setv route (source-of topic))
  (defn authorize []
    (when (not (and (isinstance topic Expression)
                    (member? board actor route)
                    (member? board reviewer route)))
      (raise (ValueError "Usage review requires both actors to belong to the topic."))))
  (defn finding-event [count]
    (when (or (is-not (type count) int) (< count 0))
      (raise (ValueError "A usage finding requires a nonnegative integer count.")))
    (+ "usage-review:" (json.dumps [route actor reviewer count])))
  (defn receipts [stage status decision]
    (authorize)
    (matching-project-activity journal actor stage status decision))
  (defn prior-finding [count]
    (authorize)
    (topic-event board reviewer topic (finding-event count)))
  (defn post-finding [count]
    (with [board]
      (authorize)
      (send! board (finding-event count) reviewer topic `(usage-finding ~count))))
  {"usage-receipts" receipts "prior-usage-finding" prior-finding "post-usage-finding!" post-finding})

(defn usage-review-run-bindings [journal board reviewer topic grant]
  "Review run-level reproduce errors under a host grant of (journal path, reviewer, topic source[, parent ID])."
  (import json)
  (import contextlib [closing])
  (import hashlib [sha256])
  (import agent_forms [source-of])
  (import mail_store [member? publish-topic! topic-event])
  (setv path (.resolve (Path journal.path)) route (source-of topic))
  (defn authorize []
    (when (not (and (isinstance topic Expression)
                    (isinstance grant tuple)
                    (in (len grant) [3 4])
                    (= (cut grant 1 3) #(reviewer route))
                    (isinstance (get grant 0) #(str Path))
                    (= path (.resolve (Path (get grant 0))) (.resolve (Path journal.path)))
                    (member? board reviewer route)))
      (raise (ValueError "Run usage review requires a matching host grant and topic membership."))))
  (authorize)
  ;; Count and post from the same immutable snapshot, minted only by this binding.
  (defclass RunEvidence [tuple])
  (defn evidence []
    (authorize)
    (with [db (closing (.connect journal))]
      (if (.fetchone (.execute db "SELECT 1 FROM sqlite_master WHERE type='table' AND name='project_checks'"))
        (RunEvidence (map tuple (.execute db "SELECT id, started_at FROM project_checks WHERE stage='reproduce' AND outcome='error' ORDER BY id")))
        (RunEvidence))))
  (defn finding-key [rows count]
    (when (not (and (is (type rows) RunEvidence) (is (type count) int) (= count (len rows))))
      (raise (ValueError "A run finding requires its scoped evidence and matching count.")))
    (setv ref (.hexdigest (sha256 (.encode (json.dumps ["reproduce-error" (str path) rows])))))
    #((+ "usage-review:reproduce-error:" (json.dumps [route reviewer ref #* (cut grant 3 None)])) ref))
  (defn prior-finding [rows count]
    (authorize)
    (topic-event board reviewer topic (get (finding-key rows count) 0)))
  (defn post-finding [rows count]
    (setv [event ref] (finding-key rows count))
    (publish-topic! board authorize event reviewer topic `(usage-finding reproduce-error ~count ~ref)
                    #* (cut grant 3 None)))
  {"usage-evidence" evidence "prior-review-finding" prior-finding "post-review-finding!" post-finding})

(defn milestone-bindings []
  "Supply checked recall, its inert data, and reviewed to the project strategy."
  (setv entries (read-form (.read-text (/ root "milestones.arti") :encoding "utf-8")))
  (when (not (isinstance entries List))
    (raise (ValueError "milestones.arti must contain one vector.")))
  {"recall" (library "recall") "milestones" entries "reviewed" (library "reviewed")})
