"""Exercise checked skill synthesis, deployment, and reuse through real project CI."""
(import argparse json os shutil time)
(import contextlib [closing])
(import copy [deepcopy])
(import live_world [authorize-skill contracts environment holdouts pure skill-suite])
(import pathlib [Path])
(import git_publish [git])
(import harness_evolution [study strategy-ops])
(import inference [CallBudget])
(import live_checkpoint [Checkpoints])
(import prog_checkpoint [freeze])
(import prog_eval [Need read-prog])
(import prog_live [run-live])
(import prog_store [Space])
(import project_agent [deployed-strategy experiment policy strategy-route])
(import project_fixture [replay])
(import releases [open-store])

(setv root (. (.resolve (Path __file__)) parent)
      live-limit 32
      test-imports "(import unittest)\n(import pathlib [Path])\n(import prog_eval [read-prog])\n(defn skill-form [] (read-prog (.read-text (.with-name (Path __file__) \"skill.arti\"))))\n")

(defn require-proof [condition message]
  (when (not condition) (raise (ValueError message))))

(defn seed-project [repo name goal]
  (.mkdir repo :parents True)
  (git repo "init" "-q" "-b" "main")
  (git repo "config" "user.name" "Live Project")
  (git repo "config" "user.email" "live-project@progp.test")
  (shutil.copyfile (/ root "prog_eval.hy") (/ repo "prog_eval.hy"))
  (for [[path source] (.items
      {"skill.arti" f"(defprog {name} [x] x)\n"
       "README.md" (+ goal "\nImplement only skill.arti; preserve its defprog name and [x] signature.\n"
                     "The host binds min, max and + as pure capabilities. In Hy tests, call "
                     "(compile-prog (read-prog source) {\"min\" min \"max\" max \"+\" add}), "
                     "with add imported from operator, then call the returned function on integers.\n")
       "GUIDELINES.md" "Review the integer contract and preserve the checked skill signature. Do not modify the evaluator or existing tests.\n"
       "test_base.hy" (+ test-imports f"(defclass Seed [unittest.TestCase]\n  (defn test-signature [self]\n    (.assertEqual self (cut (skill-form) 0 3) '(defprog {name} [x]))))\n")})]
    (.write-text (/ repo path) source :encoding "utf-8"))
  (git repo "add" "--" "README.md" "GUIDELINES.md" "skill.arti" "prog_eval.hy" "test_base.hy")
  (git repo "-c" "commit.gpgsign=false" "commit" "-qm" "Seed a checked skill and its signature test"))

(defn fixture-model [goal body inputs outputs]
  (setv test (+ test-imports
    "(import operator [add])\n(import prog_eval [compile-prog])\n"
    "(defclass Contract [unittest.TestCase]\n  (defn test-values [self]\n"
    "    (setv skill (compile-prog (skill-form) {\"min\" min \"max\" max \"+\" add}))\n"
    f"    (.assertEqual self (list (map skill {inputs})) {outputs})))\n"))
  (replay `(milestone ~goal ["skill.arti"] "Retain the checked signature.")
          `(acceptance "test_contract.hy" ~test)
          `(edits (edit-form "skill.arti" [3] x ~body))
          '(review "The change keeps the unary checked signature and tests the result on several integers." 8)))

(defn develop-skill [out name route winner provider]
  (setv [goal body inputs outputs] (get contracts name)
        folder (/ out name) repo (/ folder "project") run (/ folder "run")
        begin (time.monotonic)
        backend (if provider "subscription" "fixture")
        model (or provider (fixture-model goal body inputs outputs)))
  (seed-project repo name goal)
  (setv token (.set strategy-route route))
  (try
    (setv report (experiment repo "main" None goal model run :backend backend :branch "candidate"))
    (finally (.reset strategy-route token)))
  (require-proof (= (get report "status") "passed")
                 (+ name ": " (.get report "error" "project experiment failed")))
  (require-proof (= (get report "strategy" "revision") winner)
                 "Project experiment did not use the selected developer revision.")
  (require-proof (and (get report "baseline" "passed") (get report "red" "failed")
                      (= (set (get report "changed_paths")) #{"skill.arti" (get report "test")}))
                 "Expected the real red/green experiment to publish only the skill and its acceptance test.")
  (setv commit (get report "commit")
        tip (git repo "rev-parse" "refs/heads/candidate"))
  (require-proof (= tip commit) "The published branch must point to the reported commit.")
  (setv form (read-prog (git repo "show" (+ commit ":skill.arti"))))
  (require-proof (= (list (cut form 0 3)) ['defprog (hy.models.Symbol name) '[x]])
                 "Published skill has the wrong name or signature.")
  [form {"path" (str repo) "report" (str (/ run "report.json")) "ref" "refs/heads/candidate"
         "base-commit" (get report "base") "commit" commit "developer-revision" winner
         "model-calls" (len (get report "requests"))
         "stages" (lfor request (get report "requests") (get request "stage"))
         "seconds" (- (time.monotonic) begin) "heldout-cases" (len (get holdouts name))
         "ci" {"baseline" (get report "baseline" "passed") "red" (get report "red" "failed")
               "attempts" (lfor attempt (get report "attempts")
                            [(.get (.get attempt "acceptance" {}) "passed")
                             (.get (.get attempt "regressions" {}) "passed")])
               "review-score" (get report "review" "score")}
         "model-seconds" (when provider (sum (gfor row (get report "requests") (get row "seconds"))))}])

(defn prove [out provider]
  (setv begin (time.monotonic) database (/ out "space.sqlite3")
        application (read-prog (.read-text (/ root "live-world.arti") :encoding "utf-8"))
        traces [] jobs {} proposed {} winner None evolution None evolution-calls None
        evolution-seconds None live-calls 0 allowance (CallBudget live-limit)
        marks {} first-result None)
  (defn candidate-passed [name]
    (setv (get marks name "candidate") (time.monotonic)))
  (defclass MeasuredSpace [Space]
    (defn activate [self scope candidate expected]
      (setv ident (.activate (super) scope candidate expected)
            (get marks candidate.program "activation") (time.monotonic))
      ident))
  (defn invoke [request prompt]
    (nonlocal live-calls)
    (.reserve allowance)
    (+= live-calls 1)
    (provider request prompt))
  (setv backend (when provider invoke))
  (defn tick! []
    (setv trace (get traces -1))
    (require-proof (not trace) "The task repeated its nonrepeatable tick! effect.")
    (.append trace ["tick!"]))
  (defn mark! [label value]
    (nonlocal first-result)
    (when (and (in label marks) (not (in "result" (get marks label))))
      (setv (get marks label "result") (time.monotonic)))
    (when (and (= label "reuse") (is first-result None))
      (setv first-result (time.monotonic)))
    (.append (get traces -1) [label value])
    value)
  (setv world-caps {"need" Need "tick!" tick! "mark!" mark!})
  (defn task [space world journal x clamped shifted result developer]
    (setv trace [] checkpoints [])
    (.append traces trace)
    (defn on-break [pending]
      (setv effects (deepcopy trace)
            name pending.request.name
            contract (get contracts name 0)
            payload (freeze pending world.runner)
            ident (.save journal world.id payload effects contract))
      (.append checkpoints ident)
      (defn record-candidate [revision evidence]
        (when (= (get evidence "source") "candidate")
          (setv evidence (| evidence {"suite" (skill-suite name)})))
        (.record journal ident revision.id evidence))
      (defn claim-checkpoint []
        (.claim journal ident))
      #(record-candidate claim-checkpoint))
    (setv value (run-live world.runner [x] space environment developer :on-break on-break))
    (require-proof (= value result) "The application returned the wrong result.")
    (require-proof (= trace [["tick!"] ["clamp" clamped] ["offset" shifted] ["reuse" result]])
                   f"Unexpected world effects: {trace}")
    {"input" x "result" value "effects" trace "checkpoints" checkpoints})
  (defn retained [space]
    (dfor name jobs name (. (.active space environment name) id)))
  (defn no-synthesis [need]
    (raise (ValueError f"An installed skill unexpectedly needed synthesis: {need.name}")))

  (with [db (closing (open-store (str database)))]
    (setv space (MeasuredSpace db pure)
          strategy-space (Space db (dict.fromkeys strategy-ops (fn [#* _] None)))
          baseline (.commit strategy-space (read-prog (.read-text (/ root "fixtures" "project-strategy-baseline.arti"))))
          route (fn [] baseline))
    (for [[name cases] (.items holdouts)]
      (require-proof (is (.active space environment name) None) "Expected a fresh skill route.")
      (authorize-skill space name cases candidate-passed))
    (defn develop [need]
      (nonlocal route winner evolution evolution-calls evolution-seconds)
      (setv started (time.monotonic))
      (require-proof (isinstance need Need) "Expected a synthesis break.")
      (setv name need.name trace (get traces -1))
      (require-proof (and (in name contracts) (not (in name jobs))
                          (is (.active space environment name) None))
                     "Unexpected or duplicate synthesis break.")
      (setv (get marks name) {"begin" started})
      (if (= name "clamp")
          (require-proof (and (not jobs) (= (tuple need.args) #(12)) (= trace [["tick!"]]))
                         "The first break must follow exactly one tick!.")
          (do
            (setv first (.active space environment "clamp"))
            (require-proof (and (= (list jobs) ["clamp"]) first (= first.form (get proposed "clamp"))
                                (= (tuple need.args) #(10)) (= trace [["tick!"] ["clamp" 10]]))
                           "Evolution must happen after the first installation, inside the unfinished task.")
            (setv (get jobs "clamp" "route-after") first.id
                  start (time.monotonic) calls-before live-calls
                  evolution (study (/ out "evolution") backend)
                  evolution-seconds (- (time.monotonic) start)
                  evolution-calls (- live-calls calls-before)
                  winner (get evolution "winner")
                  route (deployed-strategy (/ out "evolution" "space.sqlite3")))
            (require-proof (and (!= winner (get evolution "incumbent")) (= (. (route) id) winner))
                           "Expected the benchmark winner to be deployed before the second experiment.")))
      (setv [form info] (develop-skill out name route (if winner winner baseline.id) backend)
            (get proposed name) form
            (get jobs name) (| info {"route-before" None "need-args" (list need.args)}))
      form)
    (setv world (.commit (Space db world-caps) application)
          application-id world.id
          journal (Checkpoints db)
          warm (task space world journal 12 10 13 10 develop))
    (require-proof (= (list jobs) ["clamp" "offset"]) "Expected exactly two ordered synthesis breaks.")
    (for [name jobs]
      (setv active (.active space environment name))
      (require-proof (and active (= active.form (get proposed name))) "The published skill was not retained.")
      (setv (get jobs name "route-after") active.id))
    (setv installed (retained space) calls-after-warm live-calls
          next-task (task space world journal -6 0 3 3 no-synthesis))
    (require-proof (= (retained space) installed) "A new task changed an installed route."))

  (with [db (closing (open-store (str database)))]
    ;; Reload the pinned application with explicit world bindings, separate
    ;; from the pure bindings used for the installed skills.
    (setv space (Space db pure)
          world (.load (Space db world-caps) application-id)
          journal (Checkpoints db))
    (require-proof (= (retained space) installed) "The installed routes did not survive reopening.")
    (setv reopened (task space world journal 5 5 8 8 no-synthesis))
    (require-proof (= (retained space) installed) "The reopened task changed an installed route."))
  (require-proof (= live-calls calls-after-warm) "Skill reuse made an unexpected model call.")
  (for [[name job] (.items jobs)]
    (setv timing (get marks name) started (get timing "begin")
          candidate (get timing "candidate") activation (get timing "activation")
          result (get timing "result"))
    (require-proof (<= started candidate activation result first-result) "Invalid synthesis timing.")
    (setv (get job "latency") (dfor key ["candidate" "activation" "result"]
                                    key (- (get timing key) started))))
  (setv critical {"seconds" (- first-result (get marks "clamp" "begin"))
                  "project-calls" (sum (gfor job (.values jobs) (get job "model-calls")))
                  "subscription-calls" calls-after-warm})
  (setv summary {"backend" (if provider "subscription" "fixture") "skills" jobs
                 "seconds" (- (time.monotonic) begin) "live-model-calls" live-calls "live-call-limit" live-limit
                 "developer-before" baseline.id "winner-revision" winner
                 "evolution" {"report" (str (/ out "evolution" "report.json"))
                              "seconds" evolution-seconds "live-model-calls" evolution-calls}
                 "critical-path" critical
                 "application-revision" application-id
                 "routes" installed "warm-task" warm
                 "new-task" (| next-task {"synthesis-breaks" 0})
                 "reopened-task" (| reopened {"synthesis-breaks" 0})})
  (.write-text (/ out "summary.json") (+ (json.dumps summary :indent 2) "\n"))
  summary)

(defn main []
  (setv cli (argparse.ArgumentParser :description __doc__)
        modes (.add-mutually-exclusive-group cli :required True))
  (.add-argument modes "--fixture" :action "store_true")
  (.add-argument modes "--live" :action "store_true")
  (.add-argument cli "--out" :type Path :required True)
  (setv args (.parse-args cli) out (.resolve args.out)
        old-state (.get os.environ "XDG_STATE_HOME") old-effort (get policy "effort"))
  (.mkdir out :parents True :exist-ok False)
  (try
    (setv (get os.environ "XDG_STATE_HOME") (str (/ out "state"))
          (get policy "effort") "high" provider None)
    (when args.live
      (import subscription [subscription-client])
      (setv provider (subscription-client :prompt_limit 98304)))
    (prove out provider)
    (print (/ out "summary.json"))
    (finally
      (setv (get policy "effort") old-effort)
      (if (is old-state None)
          (.pop os.environ "XDG_STATE_HOME" None)
          (setv (get os.environ "XDG_STATE_HOME") old-state)))))

(when (= __name__ "__main__") (main))
