(import programs [repository clamp-goal])
(import agent_forms [compile-agent read-agent])
(import pathlib [Path])
(import inference [configure standard])
(import runtime [run-demo])

(defmacro defagent [name params #* body]
  `(do (defn ~name ~params ~@body)
       (setv (. ~name agent-form) '(defagent ~name ~params ~@body))
       ~name))

(defmacro until [condition #* body]
  `(while (not ~condition) ~@body))

(setv coder-form (read-agent (.read-text (.with-name (Path __file__) "coder.arti") :encoding "utf-8"))
      coder (compile-agent coder-form)
      coder.agent-form coder-form)

(when (= __name__ "__main__")
  (run-demo (fn [invoke] (coder (configure (repository None clamp-goal) invoke standard) clamp-goal))
            (get clamp-goal :contract)
            "(min upper (max lower value))" :allow-subscription True))
