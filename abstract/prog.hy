(defclass Unsolved [Exception]
  (defn __init__ [self form evidence]
    (.__init__ (super) "Edit budget exhausted.")
    (setv self.form form  self.evidence evidence)))

(defn check-fuel [fuel]
  (when (or (is-not (type fuel) int) (< fuel 0))
    (raise (ValueError "fuel must be a nonnegative integer"))))

(defn prog [form judge edit fuel]
  "Return the first form that judge accepts. Each edit consumes one unit of fuel."
  (check-fuel fuel)
  (for [remaining (range fuel -1 -1)]
    (setv evidence (judge form))
    (when (is evidence None) (return form))
    (when (= remaining 0) (raise (Unsolved form evidence)))
    (setv form (edit form evidence))))

(defn then-state [state next-step]
  "Run next-step on success, now or after the pending child finishes."
  (match state
    ["done" value] (next-step value)
    ["failed" _] state
    ["waiting" request resume]
      #("waiting" request (fn [reply] (then-state (resume reply) next-step)))
    _ (raise (ValueError "Expected a done, failed, or waiting state."))))

(defn prog-waiting [form judge edit fuel]
  "Like prog, but judge and edit return states. Exhaustion fails with the last evidence."
  (check-fuel fuel)
  (setv ready (object))  ; Private state for a candidate ready to judge.
  (defn attempt [candidate remaining]
    (defn judged [evidence]
      (cond
        (is evidence None) #("done" candidate)
        (= remaining 0) #("failed" evidence)
        True (then-state (edit candidate evidence)
               (fn [revised] #(ready revised (- remaining 1))))))
    (then-state (judge candidate) judged))
  (defn drive [state]
    (while True
      (match state
        [tag candidate remaining] :if (is tag ready)
          (setv state (attempt candidate remaining))
        ["waiting" request resume]
          (return #("waiting" request (fn [reply] (drive (resume reply)))))
        _ (return state))))
  (drive #(ready form fuel)))
