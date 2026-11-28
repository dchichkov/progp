(require coder [defagent])
(import coder [coder])
(import programs [repository evaluate])
(import inference [configure standard])
(import runtime [run-demo])
(import prog_library)
(import prog_search [pmap])
(import copy [deepcopy])
(import itertools [product])
(import time)
(import identity [fresh-address resident])

(setv median-goal
  {:name "median" :contract "Return the middle of three integers in any order, including ties."
   :params '[left middle right] :initial '(max left middle)
   :examples [[[9 1 5] 5] [[-8 3 -4] -4] [[6 6 1] 6] [[4 7 7] 7] [[9 3 -8] 3]]
   :holdout (lfor args (product (range -2 3) :repeat 3) [args (get (sorted args) 1)])})

(setv shared (dict standard :cache_key "articoder-median-v1")
      workers [[shared "Look for a short comparison network."]
               [(dict shared :effort "medium") "Reason from order statistics."]
               [(dict shared :model "gpt-6-sol" :tier "flex") "Consider both ties and permutations."]])

(defn fork [repo n]
  (when (not (and (is (type n) int) (<= 1 n 128)))
    (raise (ValueError "Choose an integer fork count from 1 to 128.")))
  (setv pool (get repo :workers)
        size (len pool))
  (when (= size 0)
    (raise (ValueError "Choose a nonempty worker pool.")))
  (setv branches [] width (len (str n)))
  (for [index (range n)]
    (setv [policy strategy] (get pool (% index size))
          history (deepcopy (get repo :history))
          branch (dict repo)
          (get branch :principal) (._replace (resident repo) :address (fresh-address))
          (get branch :history) history
          (get branch :base-index) (- (len history) 1)
          (get branch :label) (+ "fork-" (.zfill (str (+ index 1)) width) " ")
          (get branch :strategy) strategy
          branch (configure branch (get repo :invoke) policy))
    (.append branches branch))
  branches)

(defn parallel-map [develop branches]
  (defn run [branch]
    (try (develop branch)
         (except [error [RuntimeError ValueError]]
           (setv (get branch :error) (str error))
           branch)))
  (pmap run branches))

(defn evaluator [goal]
  (setv holdout (dict goal) (get holdout :examples) (get goal :holdout))
  (defn score [branch]
    (setv revision (get branch :history -1)
          label (.strip (get branch :label))
          calls (get branch :calls)
          cost (if (all (gfor call calls (is-not (get call "usd") None)))
                   (sum (gfor call calls (get call "usd"))) (float "inf")))
    (when (in :error branch)
      (print f"{label} excluded: {(get branch :error)}")
      (return None))
    (setv failures (evaluate revision holdout)
          total (len (get goal :holdout))
          comparisons (.count (get revision :source) "("))
    (print f"{label} held-out {(- total (len failures))}/{total}, {comparisons} comparisons, estimated ${cost :.6f}")
    (when (not failures) #(comparisons cost label)))
  score)

(defn best [branches score]
  (setv ranked [] costs (lfor branch branches call (get branch :calls) (get call "usd")))
  (for [branch branches]
    (setv rank (score branch))
    (when (is-not rank None) (.append ranked [rank branch])))
  (setv known (sum (gfor cost costs :if (is-not cost None) cost)))
  (print f"{(len costs)} calls, known estimated cost ${known :.6f}, {(.count costs None)} unpriced")
  (when (not ranked) (raise (RuntimeError "No fork passed the evaluator.")))
  (setv [rank winner] (min ranked :key (fn [entry] (get entry 0)))
        revision (get winner :history -1))
  (print f"Selected {(get winner :label)}{(get revision :source)}")
  (| revision {:parent (get winner :history (get winner :base-index) :source)
               :rank rank :policy (get winner :policy) :calls (get winner :calls)}))

(defagent parallel-coder [repo goal n]
  ((prog_library.library "search" {"fork" fork "best" best "pmap" parallel-map})
   repo goal n coder (evaluator goal)))

(defn demo [invoke]
  (setv repo (repository None median-goal) (get repo :invoke) invoke (get repo :workers) workers
        start (time.monotonic)
        winner (parallel-coder repo median-goal 3))
  (print f"Wall time {(- (time.monotonic) start) :.2f}s")
  winner)

(when (= __name__ "__main__")
  (run-demo demo (get median-goal :contract) "(max (min left middle) (min (max left middle) right))"))
