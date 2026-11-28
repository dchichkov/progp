(import threading unittest)
(import prog_search [pmap])

(defclass SearchOrder [unittest.TestCase]
  (defn test-two-branches-overlap-and-finish-out-of-order [self]
    (setv late (threading.Event) start (threading.Barrier 2) order [])
    (defn run [n]
      (.wait start :timeout 3)
      (when (= n 1) (.wait late :timeout 3))
      (.append order n)
      (when (= n 2) (.set late))
      (* n n))
    (.assertEqual self (pmap run [1 2]) [1 4])
    (.assertEqual self order [2 1])))
