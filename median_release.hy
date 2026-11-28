(require releases [deftests defrelease])
(import releases [open-store commit! revision lineage evidence version deployments rollback! pin])
(import parallel [median-goal demo])
(import runtime [sol-client])
(import argparse)
(import contextlib [closing])
(import pathlib [Path])

(deftests median-checks median-goal
  (examples (get median-goal :examples))
  (orderings (get median-goal :holdout)))

(defrelease ship-median "local" median-checks)

(setv recorded-winner '(max (min left middle) (min (max left middle) right)))

(defn release-median [store source key-file]
  (setv expected (version store "local" "median")
        root (commit! store median-goal (get median-goal :initial))
        parent (if source (or expected root) root)
        candidate (cond key-file (demo (sol-client (.strip (.read-text key-file))))
                        (is-not source None) source
                        True recorded-winner)
        ident (commit! store median-goal candidate parent))
  (print f"Candidate {ident}")
  (try
    (ship-median store ident expected)
    (finally
      (for [report (evidence store ident) group (get report :groups)]
        (setv failures (get group "failures") total (get group "cases"))
        (print f"{(get group "group")}: {(- total (len failures))}/{total}")
        (when failures (print "  " (get failures 0))))))
  (print f"Active {ident}"))

(defn main []
  (setv cli (argparse.ArgumentParser :description "Test and hot-deploy median revisions locally."))
  (.add-argument cli "--store" :default "articoder.sqlite3" :help "local release database")
  (setv commands (.add-subparsers cli :dest "command" :required True)
        submit (.add-parser commands "release")
        input-group (.add-mutually-exclusive-group submit))
  (.add-argument input-group "--form" :help "submit a bare median expression")
  (.add-argument input-group "--key-file" :type Path :help "use a fresh parallel Sol winner")
  (.add-parser commands "status")
  (.add-argument (.add-parser commands "show") "revision")
  (.add-argument (.add-parser commands "call") "values" :type int :nargs 3)
  (.add-argument (.add-parser commands "rollback") "revision")
  (setv args (.parse-args cli))
  (with [store (closing (open-store args.store))]
    (try
      (match args.command
        "release" (release-median store args.form args.key-file)
        "status" (do
                   (for [[action previous ident suite] (deployments store "local" "median")]
                     (print action (or previous "empty") "->" ident))
                   (print "Active" (version store "local" "median")))
        "show" (do
                 (print (get (revision store args.revision) :source))
                 (print "Lineage" (lineage store args.revision))
                 (for [report (evidence store args.revision)] (print (hy.repr report))))
        "call" (print ((pin store "local" "median") #* args.values))
        "rollback" (print "Active" (rollback! store "local" args.revision median-checks
                                              (version store "local" "median"))))
      (except [error [OSError ValueError RuntimeError]] (.exit cli 1 (+ (str error) "\n"))))))

(when (= __name__ "__main__") (main))
