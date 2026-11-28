(defclass Unsolved [Exception]
  (defn __init__ [self form evidence]
    (.__init__ (super) "Edit budget exhausted.")
    (setv self.form form  self.evidence evidence)))

(defn prog [form judge edit fuel]
  "Return the first form that judge accepts. Each edit consumes one unit of fuel."
  (when (or (is-not (type fuel) int) (< fuel 0))
    (raise (ValueError "fuel must be a nonnegative integer")))
  (for [remaining (range fuel -1 -1)]
    (setv evidence (judge form))
    (when (is evidence None) (return form))
    (when (= remaining 0) (raise (Unsolved form evidence)))
    (setv form (edit form evidence))))
