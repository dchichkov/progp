"""Integer skill contracts and the independent simulator admission gate."""
(import operator [add])
(import prog_eval [compile-prog])

(setv environment "live-world"
      pure {"min" min "max" max "+" add}
      contracts {"clamp" ["Clamp the integer x to the inclusive range 0 through 10."
                          '(max 0 (min 10 x)) "[-4 4 17]" "[0 4 10]"]
                 "offset" ["Return the integer x plus 3."
                           '(+ x 3) "[-7 1 6]" "[-4 4 9]"]}
      ;; These cases stay in the host, not in either Git repository or prompt.
      holdouts {"clamp" #(#(-71 0) #(-1 0) #(0 0) #(2 2) #(9 9) #(10 10) #(31 10) #(106 10))
                "offset" #(#(-99 -96) #(-2 1) #(0 3) #(8 11) #(19 22) #(100 103))})

(defn skill-suite [name] f"{name}-integer-holdout-v1")

(defn evaluate-skill [rev cases]
  (setv passed
    (and (= rev.params #("x"))
         (let [skill (compile-prog rev.form pure)]
           (all (gfor [x expected] cases
                  (let [actual (skill x)]
                    (and (is (type actual) int) (= actual expected))))))))
  {"suite" (skill-suite rev.program) "cases" (len cases) "passed" passed})

(defn authorize-skill [space name cases [on-pass None]]
  (defn verify [rev]
    (setv passed (get (evaluate-skill rev cases) "passed"))
    (when (and passed on-pass) (on-pass name))
    passed)
  (.authorize space environment name (skill-suite name) verify))
