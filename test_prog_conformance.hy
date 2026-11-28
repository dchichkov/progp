"Public conformance cases for the program-processing language."
(import operator os threading unittest)
(import concurrent.futures [CancelledError])
(import contextvars [ContextVar])
(import pathlib [Path])
(import prog_eval [compile-prog read-prog])
(import prog_search [attempt best pmap])
(import prog_store [Space])
(import releases [open-store])
(import inference [CallBudget])

(setv root (.resolve (. (Path __file__) parent))
      arithmetic {"+" operator.add "-" operator.sub "=" operator.eq})

(defn checked [source [caps arithmetic]]
  (compile-prog (read-prog source) caps))

(defclass ProgConformance [unittest.TestCase]
  (defn test-closure-recursion-and-arbitrary-return [self]
    (setv make (checked "(defprog make [x] (let [f (fn [y] (+ x y))] f))"))
    (.assertEqual self ((make 10) 4) 14)
    (.assertEqual self ((checked "(defprog sum [n] (if (= n 0) 0 (+ n (sum (- n 1)))))") 5) 15)
    (.assertEqual self ((checked "(defprog count [f] (f 3))") (make 2)) 5)
    (.assertEqual self ((checked "(defprog datum [] '(unknown 3))")) '(unknown 3)))

  (defn test-invalid-branch-before-effect [self]
    (setv effects [])
    (with [(.assertRaises self ValueError)]
      ((checked "(defprog bad [] (emit 1) (if True 7 (import os)))" {"emit" effects.append})))
    (.assertEqual self effects [])
    (with [(.assertRaises self ValueError)] (read-prog "(defprog a [] 0) (defprog b [] 1)")))

  (defn test-ordered-shared-budget-and-ties [self]
    (setv id (ContextVar "test-identity") budget (CallBudget 7))
    (.set id "lead")
    (defn trial [n]
      (.reserve budget)
      [(.get id) n])
    (setv trials (pmap (fn [n] (attempt trial n)) (range 128)))
    (.assertEqual self (lfor t trials (get t "value")) (list (range 128)))
    (.assertEqual self (sum (gfor t trials (is (get t "error") None))) 7)
    (.assertEqual self (.remaining budget) 0)
    (.assertEqual self (pmap (fn [n] (pmap (fn [k] (+ k n)) [1 2])) [3 5]) [[4 5] [6 7]])
    (.assertEqual self (best ["incumbent" "candidate"] (fn [x] 7)) "incumbent")
    (with [(.assertRaises self CancelledError)]
      (attempt (fn [_] (raise (CancelledError))) 1)))

  (defn test-pinning-authority-and-structural-edit [self]
    (setv db (open-store ":memory:") space (Space db arithmetic))
    (.addCleanup self db.close)
    (setv original (.commit space (read-prog "(defprog inc [x] (+ x 0))"))
          branches (.fork space original 128)
          revised (.edit space (get branches 3) [3 2] '0 '1))
    (.assertEqual self (len branches) 128)
    (.assertEqual self (original 3) 3)
    (.assertEqual self ((.load space revised.id) 3) 4)
    (.assertNotEqual self original.id revised.id)
    (.authorize space "sim" "inc" "heldout-increment" (fn [p] (= (p 17) 18)))
    (with [(.assertRaises self ValueError)] (.activate space "sim" original None))
    (.assertIsNone self (.active space "sim" "inc"))
    (.activate space "sim" revised None)
    (.assertEqual self ((.active space "sim" "inc") 4) 5)
    (with [(.assertRaises self ValueError)] (.activate space "sim" revised None))
    (with [(.assertRaises self ValueError)] (.edit space revised [3 2] '0 '5))))
