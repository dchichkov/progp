"""Compare pinned witness programs on paired Git repairs without activating either."""

(import argparse os time)
(import contextlib [closing])
(import pathlib [Path])
(import tempfile [TemporaryDirectory])
(import git_publish [git])
(import prog_store [Space])
(import project_agent [digest policy save-report])
(import project_ci [check-project])
(import project_trials [max-requests publish rank seed tasks verify witness-actor])
(import releases [open-store])

(setv arms ["incumbent" "candidate"]
      checked-source (.resolve (/ (. (Path __file__) parent) "witness.arti"))
      incumbent-source "(defprog witness [prior] (retry (fn [] (check! (request!)))))"
      alternates {"event-dedup"
                    "(defn unique-events [ids]\n  (setv distinct (set ids))\n  (if (= (len distinct) (len ids)) (list ids) (sorted distinct)))"
                  "interval-coalescing"
                    "(defn coalesce [intervals] (sorted (set intervals)))"})

(defn load-pins [store]
  (defn parked [#* args]
    (raise (RuntimeError "Parked witness bindings must not be invoked.")))
  (with [db (closing (open-store (str store)))]
    (setv space (Space db (dict.fromkeys ["retry" "check!" "request!" "none?" "get"] parked))
          incumbent (.commit space incumbent-source)
          candidate (.commit space (.read-text checked-source :encoding "utf-8") incumbent))
    {"incumbent" incumbent "candidate" candidate}))

(defn alternate-base [repo original task]
  (when (!= (git repo "rev-parse" "HEAD") original)
    (raise (ValueError "Prior publication changed the seed checkout.")))
  (setv alternate (dict task)
        name (get task "name") filename (get task "file")
        (get alternate "before") (get alternates name)
        stamp "2000-01-02T00:00:00+00:00")
  (.write-text (/ repo filename) (+ (get alternate "before") "\n") :encoding "utf-8")
  (git repo "add" "--" filename)
  (git repo "-c" "user.name=Benchmark" "-c" "user.email=fixture@progp.test"
       "-c" "commit.gpgsign=false" "commit" "-qm" "Seed alternate regression"
       :env (| (dict os.environ) {"GIT_AUTHOR_DATE" stamp "GIT_COMMITTER_DATE" stamp}))
  (setv base (git repo "rev-parse" "main"))
  (when (!= (git repo "rev-parse" "main^") original)
    (raise (ValueError "The alternate trial base is not a child of the seed.")))
  #(alternate base))

(defn check-gap [repo base task]
  (setv witness (git repo "show" "prior:test_feature.hy"))
  (when (!= (.strip witness) (.strip (get task "acceptance")))
    (raise (ValueError "The prior branch did not publish the expected witness.")))
  (with [tmp (TemporaryDirectory)]
    (setv checkout (/ (Path tmp) "base"))
    (git repo "clone" "--quiet" "--no-local" "--single-branch" "--branch" "main"
         (str repo) (str checkout))
    (when (!= (git checkout "rev-parse" "HEAD") base)
      (raise (ValueError "Base check did not clone the paired commit.")))
    (setv public (check-project checkout ["test_public"]))
    (when (not (get public "passed"))
      (raise (ValueError "The alternate base failed the public baseline.")))
    (with [stream (.open (/ checkout "test_feature.hy") "x" :encoding "utf-8")]
      (.write stream (+ witness "\n")))
    (setv regression (check-project checkout ["test_feature"]))
    (when (not (get regression "failed"))
      (raise (ValueError "The prior witness did not expose the alternate regression.")))
    {"public" public "prior_witness_on_base" regression}))

(import project_trials [trial-summaries])

(defn ranking [rows task-list repeats]
  ;; project_trials calls its challenger "winner". Reuse its counts, not its
  ;; ordering: this study makes no superiority claim if any paired check fails.
  (setv inputs (lfor row rows
                 {"role" (if (= (get row "role") "candidate") "winner" "incumbent")
                  "task" (get row "task") "status" (get row "status")
                  "serial_requests" (get row "serial_requests")
                  "valid_observed_at_seconds" (.get row "valid_observed_at_seconds")})
        task-names (lfor task task-list {"name" (get task "name")})
        ;; Witness verification already recorded its verdict in the compact status field.
        summaries (trial-summaries inputs task-names
                    (fn [row] #((get row "status") (.get row "valid_observed_at_seconds"))))
        incumbent (get summaries "incumbent") candidate (get summaries "winner")
        expected (* (len task-list) repeats))
  (setv qualified (all (gfor summary [incumbent candidate]
                         (= (get summary "runs") (get summary "independent_passes") expected)))
        savings (when qualified (- (get incumbent "serial_requests") (get candidate "serial_requests")))
        improved (and qualified (> savings 0)))
  {"rule" "Prefer the candidate only if both arms pass every public and withheld check and the candidate uses strictly fewer provider calls."
   "selected" (if improved "candidate" "incumbent")
   "outcome" (cond
                (not qualified) "failed-checks-no-claim"
                improved "fewer-calls"
                True "no-improvement")
   "candidate_call_savings" savings
   "strategies" {"incumbent" incumbent "candidate" candidate}})

(defn study [out repeats factory]
  (.mkdir out :parents True :exist-ok False)
  (setv started (time.monotonic) store (/ out "space.sqlite3")
        pins (load-pins store) task-list (tasks) cases [] rows []
        report {"status" "running" "store" (str store) "repeats" repeats
                "mode" (if factory "live" "fixture")
                "repetition_kind" (if factory "subscription runs" "deterministic replays, not independent model samples")
                "model_policy" (when factory {"model" (get policy "model") "effort" (get policy "effort")})
                "actor" witness-actor "max_requests" max-requests "activated_during_trials" False
                "strategies" (dfor [role pin] (.items pins)
                               role {"id" pin.id "parent" pin.parent "program" pin.program
                                     "source" pin.source "sha256" (digest pin.source)})
                "tasks" [] "prior_runs" [] "trials" rows})
  (try
    (for [task task-list]
      (setv name (get task "name") repo (/ out name) original (seed repo task)
            prior (publish out repo original task "prior" (get pins "incumbent") None None)
            prior-path (Path (get prior "run_report")))
      (.append (get report "prior_runs") prior)
      (when (!= (get prior "status") "published")
        (raise (ValueError (+ name ": could not publish a verified fixture witness."))))
      (setv [alternate base] (alternate-base repo original task)
            gap (check-gap repo base alternate))
      (.append cases #(repo base alternate prior-path))
      (.append (get report "tasks") {"name" name "goal" (get task "goal")
                                    "seed" original "base" base "prior_branch" (get prior "branch")
                                    "prior_commit" (get prior "commit") "prior_report" (str prior-path)
                                    "base_checks" gap})
      (save-report out report))
    (for [[repo base task prior-path] cases repeat (range 1 (+ repeats 1))
          role (if (% repeat 2) arms (reversed arms))]
      (.append rows (publish out repo base task role (get pins role) repeat factory
                             :witness-from prior-path))
      (save-report out report))
    ;; Only now can any checkout receive a withheld oracle.
    (setv by-name (dfor [repo _ task _prior] cases (get task "name") #(repo task)))
    (for [row rows]
      (setv [repo task] (get by-name (get row "task")))
      (verify repo task row started)
      (save-report out report))
    (setv (get report "ranking") (ranking rows task-list repeats)
          (get report "status") "complete")
    (except [error Exception]
      (setv (get report "status") "failed" (get report "error") (str error))
      (raise))
    (finally
      (setv (get report "seconds") (- (time.monotonic) started))
      (save-report out report)))
  report)

(defn main []
  (setv cli (argparse.ArgumentParser :description __doc__)
        modes (.add-mutually-exclusive-group cli :required True))
  (.add-argument modes "--fixture" :action "store_true")
  (.add-argument modes "--live" :action "store_true")
  (.add-argument cli "--out" :required True :type Path)
  (.add-argument cli "--repeats" :type int :default 2)
  (setv args (.parse-args cli) out (.resolve args.out) factory None
        old-dir (Path.cwd) old-policy (dict policy)
        old-env (dfor key ["XDG_STATE_HOME" "GIT_CONFIG_GLOBAL" "GIT_CONFIG_NOSYSTEM"]
                  key (.get os.environ key)))
  (when (< args.repeats 1) (.error cli "--repeats must be positive."))
  (with [scratch (TemporaryDirectory)]
    (try
      (os.chdir scratch)
      (setv state (/ (Path scratch) "state"))
      (.mkdir state :mode 0o700)
      (setv (get os.environ "XDG_STATE_HOME") (str state)
            (get os.environ "GIT_CONFIG_GLOBAL") os.devnull
            (get os.environ "GIT_CONFIG_NOSYSTEM") "1")
      (when args.live
        (import subscription [subscription-client])
        (setv (get policy "model") "gpt-6.2-sol" (get policy "effort") "high"
              factory (fn [] (subscription-client :prompt_limit None))))
      (study out args.repeats factory)
      (finally
        (os.chdir old-dir)
        (.clear policy)
        (.update policy old-policy)
        (for [[key value] (.items old-env)]
          (if (is value None) (.pop os.environ key None) (setv (get os.environ key) value))))))
  (print (/ out "report.json")))

(when (= __name__ "__main__") (main))
