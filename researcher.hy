(import prog_library [library])
(require coder [defagent])
(import identity [principal])
(import coder [coder])
(import agent_forms [grammar source-of commit-agent! load-agent])
(import programs [repository clamp-goal evaluate RepairLimit])
(import parallel [median-goal])
(import inference [configure standard meter])
(import releases [open-store revision encode])
(import git_publish [experiment-base project])
(import runtime [run-demo])
(import audit [model-call disposition])
(import concurrent.futures [ThreadPoolExecutor])
(import contextlib [closing])
(import itertools [product])

(setv variation-policy (dict standard :cache_key "articoder-researcher-v1")
      repair-policy (dict standard :cache_key "articoder-repair-trials-v1"))

(defn grid [arity] (product (range -2 3) :repeat arity))

(setv search-tasks
  [(| clamp-goal {:holdout (lfor [value lower upper] (grid 3) :if (<= lower upper)
                                 [[value lower upper] (min upper (max lower value))])})
   median-goal])

(setv fresh-tasks
  [{:name "lower-middle" :contract "Return the second smallest of four integers, counting duplicates."
    :params '[red blue green gold] :initial '(min red blue)
    :examples [[[9 8 5 6] 6] [[-9 4 -9 6] -9] [[0 8 5 9] 5]]
    :holdout (lfor args (grid 4) [args (get (sorted args) 1)])}
   {:name "best-guarantee" :contract "Choose the better of two offers by their guaranteed payoff. Each offer guarantees its worse outcome. The first offer has outcomes rain and sun, the second wind and snow."
    :params '[rain sun wind snow] :initial '(max rain wind)
    :examples [[[8 4 6 5] 5] [[7 9 8 -3] 7] [[-9 1 -3 6] -3]]
    :holdout (lfor [rain sun wind snow] (grid 4)
                  [[rain sun wind snow] (max (min rain sun) (min wind snow))])}])

(setv directions ["Try using fewer tokens of failure evidence on routine repairs."
                  "Try a cheap first attempt and richer evidence on a retry."])

(defn propose-forks [agent bench]
  (when (not (in :principal bench)) (setv (get bench :principal) (principal None (getattr (get bench :invoke) "backend" "local"))))
  (setv store (get bench :store) original (get (revision store agent) :source))
  (defn propose [direction]
    (setv prompt (.join "\n" ["Revise the coding agent itself. Return its complete modified definition."
                            grammar "Parent:" original direction])
          call (model-call (get bench :invoke) variation-policy prompt (. (get bench :principal) address) "revise-coder"))
    (when (in "error" call) (raise (RuntimeError (get call "error"))))
    (setv usd (meter call variation-policy))
    (when (is usd None) (raise (RuntimeError "Missing inference price for a researcher call.")))
    (| {"direction" direction "source" (get call "source") "usd" usd "usage" (.get call "usage")
        "fixture" (.get call "fixture" False)}
       (if (in "activity_id" call) {"activity_id" (get call "activity_id")} {})))
  (with [pool (ThreadPoolExecutor :max-workers (len directions))]
    (setv forks (list (.map pool propose directions))))
  (for [fork forks]
    (try
      (setv ident (commit-agent! store (get fork "source") agent))
      (disposition (get bench :invoke) fork "stored")
      (if (= original (get (revision store ident) :source))
          (setv (get fork "skipped") "unchanged source")
          (setv (get fork "revision") ident))
      (except [error ValueError]
        (disposition (get bench :invoke) fork "rejected" (str error))
        (setv (get fork "skipped") (str error)))))
  forks)

(defn trial [run goal invoke [budget None] [priced True]]
  (setv repo (configure (repository None goal) invoke repair-policy))
  (setv (get repo :budget) budget agent-error None)
  (try (run repo goal) (except [RepairLimit] None)
       (except [error ValueError] (setv agent-error (str error))))
  (setv final (get repo :history -1)
        visible (evaluate final goal)
        hidden (evaluate final (| goal {:examples (get goal :holdout)}))
        calls (get repo :calls))
  (setv costs (lfor call calls (get call "usd")))
  (when (and priced (in None costs))
    (raise (RuntimeError "Missing inference price for a benchmark call.")))
  {"task" (get goal :name) "source" (get final :source)
   "solved" (not (or visible hidden agent-error)) "agent_error" agent-error "hidden_cases" (len (get goal :holdout))
   "hidden_failures" (len hidden) "calls" (len calls)
   "usd" (when (not (in None costs)) (sum costs)) "requests" calls})

(defn stored-trials [ident tasks bench #** trial-options]
  "Load one stored coder and run ordinary trials with the supplied options."
  (setv run (load-agent (get bench :store) ident))
  (lfor task tasks (trial run task (get bench :invoke) #** trial-options)))

(defn tournament [agents tasks bench]
  (setv scores [])
  (for [ident agents]
    (setv trials (stored-trials ident tasks bench)
          solved (sum (gfor result trials (get result "solved")))
          calls (sum (gfor result trials (get result "calls")))
          usd (sum (gfor result trials (get result "usd"))))
    (.append scores {"revision" ident "trials" trials "solved" solved "calls" calls "usd" usd})
    (print f"{(cut ident 0 12)}: {solved}/{(len tasks)} repairs, {calls} calls, ${usd :.6f}"))
  scores)

(defn best-agent [scores]
  (defn rank [score] #((- (get score "solved")) (get score "calls") (get score "usd")))
  (get (min scores :key rank) "revision"))

(defagent researcher [agent benchmark]
  (setv forks (propose-forks agent benchmark)
        candidates (lfor fork forks :if (in "revision" fork) (get fork "revision"))
        search [] confirmation [])
  (defn judge [tasks results]
    (defn score [ident]
      (setv [row] (tournament [ident] tasks benchmark))
      (.append results row)
      #((get row "solved") (- (get row "calls")) (- (get row "usd"))))
    score)
  (setv search-score (judge (get benchmark :search) search)
        fresh-score (judge (get benchmark :fresh) confirmation))
  ;; Keep the incumbent search measurement in the historical report.
  (search-score agent)
  (setv [winner search-trials fresh-trials] ((library "discover") agent candidates search-score fresh-score)
        challenger (get fresh-trials -1 "value"))
  {"identity" (. (get benchmark :principal) address) "incumbent" agent "forks" forks
   "search" search "challenger" challenger "confirmation" confirmation "winner" winner
   "rejected" (lfor row [#* search-trials #* fresh-trials] :if (get row "error") row)})

(defn experiment [store invoke]
  (setv base (experiment-base project)
        incumbent (commit-agent! store (source-of coder.agent-form))
        report (researcher incumbent {:store store :invoke invoke :search search-tasks :fresh fresh-tasks})
        usd (+ (sum (gfor fork (get report "forks") (get fork "usd")))
               (sum (gfor stage ["search" "confirmation"] score (get report stage) (get score "usd"))))
        (get report "estimated_usd") usd
        (get report "git_base") base
        (get report "policy") repair-policy)
  (with [store]
    (.execute store "CREATE TABLE IF NOT EXISTS researcher_runs (id INTEGER PRIMARY KEY, report TEXT NOT NULL)")
    (setv saved (.execute store "INSERT INTO researcher_runs(report) VALUES (?)" [(encode report)])))
  (for [fork (get report "forks")]
    (print (.get fork "revision" (.get fork "skipped")) (get fork "source")))
  (print f"Run {saved.lastrowid}, estimated ${usd :.6f}. Selected:")
  (print (get (revision store (get report "winner")) :source))
  report)

(defn fixture [policy prompt]
  (if (= policy variation-policy)
      (if (.endswith prompt (get directions 0))
          "(defagent coder [repo goal] (until (satisfies? repo goal) (revise! repo goal (first-failure repo))) repo)"
          "(defagent coder [repo goal] (unless (satisfies? repo goal) (revise! repo goal (first-failure repo))) (until (satisfies? repo goal) (revise! repo goal (context (diagnose repo) (examples goal)))) repo)")
      (cond (in (get clamp-goal :contract) prompt) "(min upper (max lower value))"
            (in (get median-goal :contract) prompt) "(max (min left middle) (min (max left middle) right))"
            (in (get fresh-tasks 0 :contract) prompt) "(min (min (max red blue) (max green gold)) (max (min red blue) (min green gold)))"
            (in (get fresh-tasks 1 :contract) prompt) "(max (min rain sun) (min wind snow))"
            True (raise (ValueError "Unknown fixture task.")))))

(defn demo [invoke]
  (with [store (closing (open-store "articoder.sqlite3"))] (experiment store invoke)))

(when (= __name__ "__main__") (run-demo demo "Revise and benchmark the coder itself" fixture))
