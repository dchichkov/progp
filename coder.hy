(import programs [repository clamp-goal diagnose satisfies? revise! test!])
(import inference [configure standard])
(import runtime [run-demo])

(defmacro defagent [name params #* body]
  `(do (defn ~name ~params ~@body)
       (setv (. ~name agent-form) '(defagent ~name ~params ~@body))
       ~name))

(defmacro until [condition #* body]
  `(while (not ~condition) ~@body))

(defagent coder [repo goal]
  (until (satisfies? repo goal)
    (revise! repo goal (diagnose repo))
    (test! repo))
  repo)

(when (= __name__ "__main__")
  (run-demo (fn [invoke] (coder (configure (repository None clamp-goal) invoke standard) clamp-goal))
            (get clamp-goal :contract)
            "(min upper (max lower value))"))
