(import hy unittest)
(import prog [Unsolved prog])
(import self_edit [seed writer shift gap-at-three one-edit-goal])

(defclass ProgTests [unittest.TestCase]
  (defn test-already-accepted [self]
    (.assertIs self (prog seed (fn [form] None) self.fail 0) seed))

  (defn test-evidence-and-fuel [self]
    (setv seen [])
    (defn judge [n] (.append seen n) 0)  ; Even zero can be failure evidence.
    (defn edit [n evidence] (.assertEqual self evidence 0) (+ n 1))
    (with [caught (.assertRaises self Unsolved)]
      (prog 10 judge edit 2))
    (.assertEqual self seen [10 11 12])
    (.assertEqual self [caught.exception.form caught.exception.evidence] [12 0]))

  (defn test-self-edit [self]
    (setv edit (hy.eval writer (globals)))
    (with [caught (.assertRaises self Unsolved)] (prog seed gap-at-three edit 1))
    (.assertEqual self caught.exception.evidence 1)
    (setv better (prog writer one-edit-goal edit 1))
    (.assertEqual self better '(fn [form gap] (shift form (min gap 2))))
    (.assertEqual self (prog seed gap-at-three (hy.eval better (globals)) 1) '(fn [x] (+ x 2)))
    (.assertEqual self (one-edit-goal writer) 1)))

(when (= __name__ "__main__") (unittest.main))
