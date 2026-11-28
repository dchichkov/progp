(import pprint [pprint])
(import programs [clamp-goal])
(import releases [open-store make-suite commit! ci! deploy! pin version deployments
                  checkpoint-invocation resume-invocation])

(defn run-demo []
  "Replay a failing clamp call from entry before deploying its tested repair."
  (setv environment "local"
        program (get clamp-goal :name)
        examples (get clamp-goal :examples)
        [args expected] (get examples 2)
        diagnostic (make-suite "diagnostic" clamp-goal [["examples" (cut examples 0 2)]])
        full (make-suite "full" clamp-goal [["examples" examples]])
        store (open-store ":memory:"))
  (try
    (setv base (commit! store clamp-goal (get clamp-goal :initial))
          diagnostic-ci (ci! store base diagnostic))
    (deploy! store environment base diagnostic None)
    (setv entry (version store environment program)
          checkpoint (checkpoint-invocation store entry args)
          observed ((pin store environment program) #* args))
    (when (= observed expected)
      (raise (ValueError "Expected the initial clamp to fail on this input.")))
    (setv child (commit! store clamp-goal '(min upper (max lower value)) base)
          full-ci (ci! store child full)
          resumed-base (resume-invocation store checkpoint)
          resumed-child (resume-invocation store checkpoint child)
          route-after-resume (version store environment program))
    (deploy! store environment child full base)
    {:base base :child child :checkpoint checkpoint :expected expected
     :observed observed :resumed-base resumed-base :resumed-child resumed-child
     :diagnostic-ci diagnostic-ci :full-ci full-ci
     :route-after-resume route-after-resume
     :route-after-deploy (version store environment program)
     :next-result ((pin store environment program) #* args)
     :deployments (deployments store environment program)}
    (finally (.close store))))

(when (= __name__ "__main__")
  (pprint (run-demo)))
