"""Activation changes the next review, not a review already waiting for its trial."""

(import hy json proc releases)
(import contextlib [closing])
(import pprint [pprint])
(import prog_eval [Need compile-prog read-prog])
(import prog_library [data library])
(import prog_store [Space])


(defn _checked [source [caps None]]
  (compile-prog (read-prog source) (| data (or caps {}))))

(defn _scores [trials]
  (lfor row trials
    {"revision" (. (get row "value") id) "score" (get row "result")}))

(setv _incumbent-source
  "(defprog reviewer [candidate]
             (let [report (trial candidate)]
               (if (< report 10) False True)))"
      _decision-source
  "(defprog decide [candidate passed]
             (if passed \"accept\" \"reject\"))")


(defn _restore-review [db checkpoint]
  (setv saved (json.loads checkpoint)
        request (get saved "request")
        args (get request "args"))
  (when (not (and (= (get saved "version") 1)
                  (= (get request "name") "trial")
                  (= (len args) 1)
                  (is (type (get args 0)) str)))
    (raise (ValueError "Not a supported review checkpoint.")))
  (setv candidate (get args 0))

  (defn pending-trial [application]
    ;; The checkpoint is already past opening the trial. Recreate only its wait.
    (when (!= application candidate)
      (raise (ValueError "Trial does not match the checkpoint.")))
    (Need "trial" application))

  ;; Replay only the checked prefix of this recipe, with no opening capability.
  ;; Rebind the stored forms in a fresh Space; never consult the active route.
  (setv runtime (Space db {"trial" pending-trial "<" (get data "<")})
        reviewer (.commit runtime _incumbent-source)
        decide (.commit runtime _decision-source))
  (when (!= [reviewer.id decide.id] (get saved "callees"))
    (raise (ValueError "Stored callees do not match the review checkpoint.")))
  (setv process (proc.launch (library "reviewed") [candidate reviewer decide])
        waiting (proc.observe process))
  (when (not (and (= (get waiting "status") "waiting")
                  (= (get waiting "request" "name") (get request "name"))
                  (= (list (get waiting "request" "args")) args)))
    (raise (ValueError "Restored review did not reach the checkpointed trial.")))
  #(reviewer process waiting))


(defn _run [db trial-supplier recover]
  (setv events [] route "local" program "reviewer" suite "review-safety/v1"
        boundary ["development-boundary" 5 True]
        search-cases [["search-low" 2 False] ["search-good" 7 True]]
        fresh-cases [["fresh-low" 4 False] ["fresh-good" 6 True]]
        gate-cases [["gate-low" 1 False] ["gate-high" 12 True]]
        reports (dfor [candidate report _]
                  [boundary #* search-cases #* fresh-cases #* gate-cases]
                  candidate report))

  (defn note [kind details]
    (.append events (| {"kind" kind} details)))

  (defn trial [candidate]
    ;; Offline trials supply recorded reports to the same checked policy.
    (if (in candidate reports)
      (get reports candidate)
      (do (note "open" {"candidate" candidate})
          (Need "trial" candidate))))

  (setv space (Space db {"trial" trial "<" (get data "<")})
        incumbent (.commit space _incumbent-source)
        reviewed (library "reviewed")
        decide (.commit space _decision-source)
        judge (_checked
          "(defprog diagnose [revision]
             (if (= (revision (get boundary 0)) (get boundary 2))
               None
               (get boundary 1)))"
          {"boundary" boundary})
        score (_checked
          "(defprog score [revision examples]
             (let [matches? (fn [case]
                              (= (revision (get case 0)) (get case 2)))]
               (len (filter matches? examples))))")
        select (_checked
          "(defprog select [incumbent challenger search-cases fresh-cases]
             (discover incumbent [challenger]
               (fn [revision] (score revision search-cases))
               (fn [revision] (score revision fresh-cases))))"
          {"discover" (library "discover") "score" score})
        develop (library "develop"))

  (defn active [] (.active space route program))

  (defn change-cutoff [revision before after]
    ;; Replace the right operand of (< report cutoff), guarded by its old value.
    (.edit space revision [3 2 1 2] (hy.as-model before) (hy.as-model after)))

  (defn activate [revision expected]
    (.activate space route revision expected)
    (setv [check] (releases.evidence db revision.id))
    (assert (and (= (get check :suite) suite) (get check :passed)))
    (note "activate" {"revision" revision.id "expected" expected
                      "suite" suite "evidence" (get check :groups)}))

  (defn blocked [kind revision expected reason]
    (setv before (. (active) id))
    (try
      (.activate space route revision expected)
      (except [error ValueError]
        (assert (in reason (str error)) (str error))
        (assert (= (. (active) id) before))
        (note kind {"revision" revision.id "expected" expected
                    "active" before "error" (str error)})
        (return)))
    (raise (AssertionError "A control unexpectedly activated its revision.")))

  (defn begin [candidate]
    (setv pin (active)
          process (proc.launch reviewed [candidate pin decide])
          waiting (proc.observe process))
    (assert (= (get waiting "status") "waiting") waiting)
    (assert (= (get waiting "request" "name") "trial"))
    (assert (= (list (get waiting "request" "args")) [candidate]))
    (note "waiting" {"revision" pin.id "state" waiting})
    #(pin process waiting))

  (defn finish [pin process waiting report]
    (proc.reply! process (get waiting "request" "id") report)
    (setv done (proc.observe process))
    (assert (= (get done "status") "done") done)
    (assert (= (get done "id") (get waiting "id")))
    (assert (= (cut (get done "evidence") 0 -1) (get waiting "evidence")))
    (note "done" {"revision" pin.id "reply" report "state" done})
    (get done "result"))

  ;; Authorization checks a shared safety floor; separate fresh trials must
  ;; show improvement over the incumbent before a successor is deployed.
  (.authorize space route program suite
    (fn [revision] (= (score revision gate-cases) (len gate-cases))))
  (activate incumbent None)
  (setv [old-pin old-process old-wait] (begin "first-application"))
  (assert (= old-pin.id incumbent.id))
  (when recover
    (setv checkpoint (json.dumps {"version" 1
                                  "callees" [old-pin.id decide.id]
                                  "process" (get old-wait "id")
                                  "request" (get old-wait "request")}))
    (note "checkpoint" {"revision" old-pin.id "state" old-wait})
    (proc.cancel! old-process (get old-wait "request" "id"))
    (setv old-process None))

  ;; Run the host trial only after the first process has suspended.
  (setv report (if (is trial-supplier None) 8 (trial-supplier)))
  (when (is-not (type report) int)
    (raise (TypeError "The trial supplier must return an integer score.")))
  (when (is-not trial-supplier None)
    (note "supplied" {"revision" old-pin.id "score" report}))

  (setv candidate (develop incumbent judge
                    (fn [revision cutoff] (change-cutoff revision 10 cutoff)) 1)
        [successor searched fresh] (select incumbent candidate search-cases fresh-cases))
  (assert (= successor.id candidate.id))
  (assert (= successor.parent incumbent.id))
  (assert (!= successor.form incumbent.form))
  (assert (= (lfor row fresh (get row "result")) [1 2]))
  (note "selected" {"revision" successor.id "search" (_scores searched)
                    "fresh" (_scores fresh)})

  (setv unsafe (change-cutoff incumbent 10 0))
  (blocked "rejected" unsafe incumbent.id "did not pass")
  (assert (= (releases.evidence db unsafe.id) []))
  (activate successor incumbent.id)

  (setv tied (change-cutoff successor 5 6)
        [retained tie-search tie-fresh] (select successor tied search-cases fresh-cases))
  (assert (= (lfor row tie-fresh (get row "result")) [2 2]))
  (assert (= retained.id successor.id (. (active) id)))
  (note "tie" {"revision" retained.id "search" (_scores tie-search)
               "fresh" (_scores tie-fresh)})
  (assert (= (score tied gate-cases) (len gate-cases)))
  (blocked "stale" tied incumbent.id "Active revision changed")

  (when recover
    (setv original-address [(get old-wait "id") (get old-wait "request" "id")]
          [old-pin old-process old-wait] (_restore-review db checkpoint))
    (note "restore" {"revision" old-pin.id "state" old-wait
                     "from-address" original-address}))

  ;; The applications receive the same report, so only the pinned policy differs.
  (setv [new-pin new-process new-wait] (begin "second-application"))
  (assert (= new-pin.id successor.id))
  (assert (!= (get old-wait "id") (get new-wait "id")))
  (assert (!= (get old-wait "request" "id") (get new-wait "request" "id")))
  (setv new-result (finish new-pin new-process new-wait report)
        still-waiting (proc.observe old-process))
  ;; Accounting can change while the pending request and its evidence do not.
  (for [key ["status" "id" "request" "evidence"]]
    (assert (= (get still-waiting key) (get old-wait key))))
  (setv old-result (finish old-pin old-process old-wait report))
  (when (is trial-supplier None)
    (assert (= [old-result new-result] ["reject" "accept"])))
  (assert (= (lfor event events :if (= (get event "kind") "open")
               (get event "candidate"))
             ["first-application" "second-application"]))
  (setv deployments (releases.deployments db route program))
  (assert (= deployments [#("deploy" None incumbent.id suite)
                          #("deploy" incumbent.id successor.id suite)]))
  {"old-revision" old-pin.id "new-revision" new-pin.id
   "old-result" old-result "new-result" new-result
   "events" events "deployments" deployments})


(defn demo [[trial-supplier None] [recover False]]
  "Run the proof in a fresh in-memory store and return a dictionary.

  Call trial-supplier once, with no arguments, while the first review waits.
  Both reviews receive its integer score (8 when no supplier is given).

  With recover, checkpoint the first trial as JSON and retire its process.
  After activation, recreate that wait with the pinned callees and fresh
  process and request IDs. The trace links the restored wait to its old address.

  Stable keys: 'old-revision' and 'new-revision' are the pinned revision IDs;
  'old-result' and 'new-result' are their application verdicts; 'events'
  is the chronological trace, including process IDs, trial IDs, and evidence."
  (with [db (closing (releases.open-store ":memory:"))]
    (_run db trial-supplier recover)))

(when (= __name__ "__main__")
  (pprint (demo)))
