(import hy)
(import hy.models [Expression Integer])
(import prog [prog])

;; Each example form has one integer literal. This is its one available edit.
(defn shift [form amount]
  (cond
    (isinstance form Integer) (Integer (+ form amount))
    (isinstance form Expression) (Expression (gfor part form (shift part amount)))
    True form))

(setv seed '(fn [x] (+ x 0))
      writer '(fn [form gap] (shift form (min gap 1))))

(defn gap-at-three [form]
  "We want f(3) = 5. Return the signed gap, or None on success."
  (or (- 5 ((hy.eval form) 3)) None))

(defn one-edit-goal [writer-form]
  "How much of the gap is left after this writer takes one step?"
  (setv edit (hy.eval writer-form))
  (gap-at-three (edit seed (gap-at-three seed))))

(defn demo []
  (setv better (prog writer one-edit-goal (hy.eval writer) 1)
        repaired (prog seed gap-at-three (hy.eval better) 1))
  (print "Original writer:" (hy.repr writer))
  (print "After editing itself:" (hy.repr better))
  (print "After editing the target:" (hy.repr repaired))
  (print "Value at 3:" ((hy.eval repaired) 3)))

(when (= __name__ "__main__") (demo))
