"""Promote a paired-trial winner only after independent host checks."""

(import hashlib json sqlite3 time)
(import types [MappingProxyType])
(import project_trials [tasks :as repair-tasks verify])
(import contextlib [closing])
(import prog_eval [compile-prog])
(import prog_store [Space])
(import project_witness [run-retry])
(import releases [open-store])
(import witness_trials [ranking])

(setv roles ["incumbent" "candidate"]
      cap-names ["request!" "check!" "retry" "none?" "get"])

(defn _need [ok message]
  (when (not ok) (raise (ValueError message))))

(defn _held-out [row]
  (setv check (.get row "holdout" {}))
  (and (is (.get check "passed") True) (= (.get check "tests") 2)))

(defn _rank [trials report ids]
  (setv repeats (get report "repeats") tasks (get report "tasks") rows (get report "trials")
        names (sorted (lfor task tasks (get task "name"))) seen (set) bases (dfor task tasks (get task "name") (get task "base")) checked []
        contracts (dfor item (repair-tasks) (get item "name") item))
  (_need (and (= (get report "status") "complete") (is (type repeats) int) (>= repeats 2)
              (= names ["event-dedup" "interval-coalescing"]) (= (len rows) (* 4 repeats)))
         "Incomplete paired study.")
  (for [row rows]
    (setv task (get row "task") role (get row "role") turn (get row "repeat")
          base (get row "base") calls (get row "serial_requests") cap (.get row "max_requests" 8)
          key #(task turn role))
    (_need (and (in task names) (in role roles) (is (type turn) int) (<= 1 turn repeats)
                (= (get row "revision") (get ids role)) (isinstance base str) base
                (is (type calls) int) (is (type cap) int) (<= 0 calls cap) (= cap 8) (not (in key seen)))
           "Invalid or duplicate trial row.")
    (_need (= base (get bases task)) "Trial arms started at different bases.")
    (.add seen key)
    (setv branch f"{role}-{turn}" result (dict row))
    (when (= (.get row "status") "passed")
      (setv recorded (json.loads (.read-text (/ trials f"{task}-{branch}" "report.json")))
            pin (get recorded "witness_policy"))
      (_need (and (= (get recorded "status") "passed") (= (get recorded "branch") (get row "branch") branch)
                  (= (get recorded "base") base) (= (get recorded "commit") (get row "commit"))
                  (= (get pin "revision") (get ids role)) (= (len (get recorded "requests")) calls))
             "Trial summary differs from the published project run.")
      (if (_held-out row)
        (do (setv (get result "status") "published")
            (verify (/ trials task) (get contracts task) result (time.monotonic)))
        (setv (get result "status") "holdout-failed")))
    (.append checked result))
  #((ranking checked tasks repeats)
    (lfor row checked (dfor field ["task" "role" "repeat" "commit" "status" "holdout"]
                         field (.get row field)))))

(defn _probe [rev scenario incumbent?]
  (setv issued None latest None requests 0
        prior (when (!= scenario "no-prior") (MappingProxyType {"origin" "prior" "test" "test_old.hy" "commit" "prior-commit"}))
        unused prior)
  (defn request []
    (nonlocal requests latest)
    (_need (and (is issued None) (< requests 2)) "Fresh witness allowance exhausted.")
    (+= requests 1)
    (setv latest (MappingProxyType {"origin" "fresh" "test" f"test_new_{requests}.hy"}))
    latest)
  (defn check [proposal]
    (nonlocal issued latest unused)
    (_need (is issued None) "A red proof was already issued.")
    (cond
      (and (is-not unused None) (is proposal unused))
        (do (setv unused None) (when (= scenario "stale") (return None)))
      (and (is-not latest None) (is proposal latest))
        (do (setv latest None) (when (and (= scenario "no-prior") (= requests 1)) (return None)))
      True (raise (ValueError "Expected an unused host-issued proposal.")))
    (setv issued (MappingProxyType (| (dict proposal) {"outcome" "red" "tests" 1 "base" "current-base"
                                         "module" (.removesuffix (get proposal "test") ".hy")})))
    issued)
  (setv run (compile-prog rev.form {"request!" request "check!" check "retry" run-retry
                                    "none?" (fn [x] (is x None)) "get" (fn [x key] (get x key))})
        result (run prior))
  (and (is-not issued None) (is result issued)
       (or incumbent? (!= scenario "reusable") (= requests 0))))

(defn release [trials out]
  (setv started (time.monotonic) store (/ out "space.sqlite3") evidence {})
  (.mkdir out :parents True :exist-ok False)
  (setv report (json.loads (.read-text (/ trials "report.json") :encoding "utf-8"))
        refs (get report "strategies") ids (dfor role roles role (get refs role "id")))
  (_need (all (gfor ident (.values ids) (and (isinstance ident str) ident))) "Invalid revision IDs.")
  (setv [score rechecks] (_rank trials report ids) uri (+ (.as-uri (.resolve (/ trials "space.sqlite3"))) "?mode=ro"))
  (with [source (closing (sqlite3.connect uri :uri True)) target (closing (sqlite3.connect store))]
    (.backup source target))
  (with [db (closing (open-store (str store)))]
    (setv space (Space db (dict.fromkeys cap-names (fn [#* args] (raise (RuntimeError "Unbound witness operation.")))))
          incumbent (.load space (get ids "incumbent")) candidate (.load space (get ids "candidate")))
    (_need (and (= incumbent.program candidate.program "witness") (is incumbent.parent None)
                (= candidate.parent incumbent.id (get refs "candidate" "parent"))) "Invalid witness lineage.")
    (for [[role rev] [["incumbent" incumbent] ["candidate" candidate]]]
      (_need (= (get refs role "sha256") (.hexdigest (hashlib.sha256 (.encode rev.source))))
             "Mismatch between the study and stored policy source."))
    (defn evaluate [rev]
      (setv checks {})
      (for [scenario ["no-prior" "stale" "reusable"]]
        (setv (get checks scenario)
          (try (_probe rev scenario (= rev.id incumbent.id)) (except [Exception] False))))
      (setv (get evidence rev.id) checks)
      (all (.values checks)))
    (_need (evaluate incumbent) "Incumbent failed host witness checks.")
    (setv selected (if (evaluate candidate) (get score "selected") "incumbent"))
    (.authorize space "project" "witness" "witness-release/v1" evaluate)
    (when (is (.active space "project" "witness") None) (.activate space "project" incumbent None))
    (setv winner (.activate space "project" (if (= selected "candidate") candidate incumbent) incumbent.id)))
  (setv result {"winner" winner "incumbent" incumbent.id "selected" selected
                "store" (str store) "seconds" (- (time.monotonic) started)})
  (.write-text (/ out "proof.json") (json.dumps (| result {"ranking" score "evidence" evidence "rechecks" rechecks}) :indent 2)
               :encoding "utf-8")
  result)
