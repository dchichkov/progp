(import hy unittest)
(import operator [ge lt])
(import process [active deploy! develop! all-judges ab-judge writer-example
                 advance! development step-at-three two-edit-goal])
(import prog [Unsolved prog])
(import self_edit [seed writer shift])

(defclass ProcessTests [unittest.TestCase]
  (defn test-develop-rejects-a-stale-base [self]
    (setv history [seed] [base _] (active history))
    (defn judge [form]
      (deploy! history base form)
      None)
    (with [(.assertRaisesRegex self ValueError "Active revision changed")]
      (develop! history judge self.fail 0))
    (.assertEqual self (active history) #(1 seed))
    (.assertEqual self history [seed seed]))

  (defn test-unsolved-form-stays-inactive [self]
    (setv history [seed])
    (with [caught (.assertRaises self Unsolved)]
      (develop! history (fn [form] 0) (fn [form evidence] (shift form 1)) 1))
    (.assertEqual self [caught.exception.form caught.exception.evidence] [(shift seed 1) 0])
    (.assertEqual self history [seed]))

  (defn test-all-judges-preserves-first-evidence [self]
    (setv judge (all-judges (fn [form] None) (fn [form] 0) self.fail))
    (.assertIs self (judge seed) 0)
    (.assertIsNone self ((all-judges (fn [form] None)) seed)))

  (defn test-ab-judge-pins-its-baseline-and-uses-the-preference [self]
    (setv history [10] tried [])
    (defn trial [form]
      (.append tried form)
      form)
    (setv judge (ab-judge (get (active history) 1) trial lt))
    (deploy! history 0 8)
    (.assertEqual self (judge 10) {:baseline 10 :candidate 10})
    (.assertIsNone self (judge 9))
    (.assertEqual self tried [10 10 9])
    (.assertIsNone self ((ab-judge 10 (fn [form] form) ge) 10)))

  (defn test-the-deployed-writer-develops-the-target [self]
    (setv [writers targets] (writer-example))
    (.assertEqual self writers [writer '(fn [form gap] (shift form (min gap 2)))])
    (.assertEqual self targets [seed '(fn [x] (+ x 2))]))

  (defn test-development-produces-a-successor-that-passes-the-guard [self]
    (setv history [development])
    (with [(.assertRaises self Unsolved)]
      ((hy.eval development) seed step-at-three))
    (.assertIsNone self (advance! history two-edit-goal (fn [form] 0)))
    (.assertEqual self history [development])
    (advance! history two-edit-goal two-edit-goal)
    (setv [revision successor] (active history))
    (.assertEqual self #(revision successor) #(1 '(fn [form judge] (prog form judge shift 2))))
    (.assertEqual self ((hy.eval successor) seed step-at-three) '(fn [x] (+ x 2)))))

(when (= __name__ "__main__") (unittest.main))
