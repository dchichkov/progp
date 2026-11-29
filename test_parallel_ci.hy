(import unittest)
(import unittest.mock [patch])
(import concurrent.futures [ThreadPoolExecutor])
(import contextvars [ContextVar copy-context])
(import threading [Barrier Lock])
(import project-ci :as ci)

(defn verdict [tests passed failed #** extra]
  (| {"tests" tests "passed" passed "failed" failed "code" (if passed 0 1) "log" ""} extra))

(defclass ParallelCI [unittest.TestCase]
  (defn test_shared_pool_and_caller_context [self]
    (setv calls [] lock (Lock) pair (Barrier 2) active 0 peak 0
          caller (ContextVar "test_caller"))
    (defn check [checkout modules deadline]
      (nonlocal active peak)
      (.assertEqual self (.get caller) checkout)
      (with [lock]
        (+= active 1)
        (setv peak (max peak active) first-pair (< (len calls) 2))
        (.append calls [checkout modules deadline]))
      (try
        (when first-pair (.wait pair :timeout 5))
        (verdict (len modules) True False)
        (finally (with [lock] (-= active 1)))))
    (defn check-one [name]
      (setv token (.set caller name))
      (try (ci.check-project name ["a" "b" "c" "d" "e"])
           (finally (.reset caller token))))
    (with [p (patch.object ci "_check_sandbox" check)
           _ (ci.ci-workers 2)
           callers (ThreadPoolExecutor :max_workers 2)]
      (setv jobs (lfor name ["left" "right"] (.submit callers (. (copy-context) run) check-one name)))
      (for [job jobs]
        (setv result (.result job :timeout 10))
        (.assertTrue self (get result "passed"))
        (.assertEqual self (get result "tests") 5)))
    (.assertEqual self peak 2)
    (for [name ["left" "right"]]
      (setv shards (lfor [owner group deadline] calls :if (= owner name) [group deadline]))
      (.assertEqual self (sorted (gfor [group _] shards item group item)) ["a" "b" "c" "d" "e"])
      (.assertEqual self (len (sfor [_ deadline] shards deadline)) 1)))

  (defn test_verdicts_across_modules [self]
    (setv green (verdict 2 True False) red (verdict 1 False True)
          invalid (verdict 1 False False) empty (verdict 0 False False :_empty True))
    (for [[shards expected] [[[green empty] [2 True False]] [[empty empty] [0 False False]]
                             [[green red empty] [3 False True]] [[red invalid] [2 False False]]
                             [[green (verdict 0 False False)] [2 False False]]]]
      (with [(.subTest self :shards shards)]
        (setv result (ci._combine-shards shards))
        (.assertEqual self (lfor key ["tests" "passed" "failed"] (get result key)) expected)))
    (for [n [False 0 -1]]
      (with [_ (.assertRaises self ValueError) _ (ci.ci-workers n)] None)))

  (defn test_one_worker_keeps_suite_together [self]
    (setv modules ["a" "b"] calls [])
    (defn check [checkout group deadline]
      (.append calls [group deadline])
      (verdict 0 False False :_empty True))
    (with [_ (patch.object ci "_check_sandbox" check) _ (ci.ci-workers 1)]
      (.assertEqual self (ci.check-project None modules) (verdict 0 False False)))
    (.assertEqual self (len calls) 1)
    (.assertEqual self (get calls 0 0) modules)
    (.assertIsInstance self (get calls 0 1) float)))
