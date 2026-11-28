(import json sqlite3 unittest hy releases)
(import contextlib [closing])
(import pathlib [Path])
(import tempfile [TemporaryDirectory])
(import programs [clamp-goal])
(import releases [open-store commit! encode revision-id])

(defclass RestartBoundaryTests [unittest.TestCase]
  (defn test-replay-pinned-clamp-or-compatible-repair [self]
    (setv checkpoint-invocation (getattr releases (hy.mangle "checkpoint-invocation") None)
          resume-invocation (getattr releases (hy.mangle "resume-invocation") None))
    (.assertTrue self (callable checkpoint-invocation) "Missing checkpoint-invocation")
    (.assertTrue self (callable resume-invocation) "Missing resume-invocation")
    (with [temp (TemporaryDirectory)]
      (setv path (/ (Path temp) "revisions.sqlite3")
            goal (| clamp-goal {:params '[lower upper value]})
            program (get goal :name)
            repair "(min upper (max lower value))"
            args [0 5 9])
      (with [store (closing (open-store path))]
        (setv base (commit! store goal (get goal :initial))
              checkpoint (checkpoint-invocation store base args))
        (setv (get args 1) 7)
        (setv saved (json.loads (json.dumps checkpoint)))
        (.assertEqual self (.get saved "revision") base)
        (.assertEqual self (.get saved "args") [0 5 9])
        (setv repaired (commit! store goal repair base)
              unrelated (commit! store goal repair)
              lifecycle (commit! store goal '(do (ci! self) (deploy! self) (min upper (max lower value))) base))
        ;; commit! prevents these parent links; seed rows to test replay validation.
        (setv ordered ["lower" "upper" "value"]
              reordered ["upper" "lower" "value"]
              incompatible (revision-id program reordered repair base)
              different-program (revision-id "otherclamp" ordered repair base))
        (with [store]
          (.executemany store "INSERT INTO revisions (id,program,params,source,parent) VALUES (?,?,?,?,?)"
            [[incompatible program (encode reordered) repair base]
             [different-program "otherclamp" (encode ordered) repair base]])))
      (with [store (closing (sqlite3.connect (+ (.as-uri path) "?mode=ro") :uri True))]
        (.assertEqual self (resume-invocation store saved) 9)
        (.assertEqual self (resume-invocation store saved repaired) 5)
        (.assertEqual self (resume-invocation store saved) 9)
        (for [[reason target] [["unrelated root" unrelated]
                               ["reordered parameters" incompatible]
                               ["different program" different-program]
                               ["lifecycle forms" lifecycle]]]
          (with [(.subTest self :reason reason)]
            (with [(.assertRaises self ValueError)]
              (resume-invocation store saved target))))))))

(when (= __name__ "__main__") (unittest.main))
