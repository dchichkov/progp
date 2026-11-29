"Benchmark, develop and deploy the actual project strategy. All projects use ordinary Git and project CI."
(import argparse json os time)
(import pathlib [Path])
(import contextlib [closing])
(import agent_forms [source-of])
(import audit [Journal])
(import git_publish [git])
(import inference [CallBudget])
(import prog_eval [read-prog])
(import prog_library [library root])
(import prog_store [Space])
(import project_agent [ask experiment policy strategy-route])
(import project_ci [check-project])
(import project_fixture [replay])
(import project_forms [edits])
(import releases [open-store])
(import repo_files [snapshot])

(setv familiar "Bound the reading to the inclusive range from zero to ten."
      unfamiliar "Keep sensor readings between zero and ten, including the endpoints."
      name "project-strategy.arti"
      strategy-ops ["recall" "milestones" "baseline!" "select!" "goal" "=" "contains?" "submitted-plan?"
                    "execute-plan" "prove-gap!" "verified-patch!" "review!"])

(defn public-plan [filename]
  (hy.as-model `(milestone ~familiar [~filename] "Review the boundary cases.")))

(defn fixture-successor [incumbent]
  (setv select `(if (= (goal) ~familiar)
                 (if (contains? files "value.hy") (select! (quote ~(public-plan "value.hy"))) (select!))
                 (select!)))
  (import project_forms [select-template-entry])
  (hy.as-model `(edits ~(select-template-entry name select))))

(defn init-project [folder]
  (.mkdir folder :parents True)
  (git folder "init" "-q" "-b" "main")
  (git folder "config" "user.name" "Fixture")
  (git folder "config" "user.email" "fixture@progp.test"))

(defn seed-project [folder contract filename source message]
  (init-project folder)
  (for [[path text] (.items {"README.md" contract
                            "GUIDELINES.md" "Review the change against its public contract."
                            "test_base.hy" "(import unittest) (defclass Base [unittest.TestCase] (defn test [self] (.assertTrue self True)))"
                            filename source})]
    (.write-text (/ folder path) text))
  (git folder "add" ".")
  (git folder "-c" "commit.gpgsign=false" "commit" "-qm" message))

(defn repair-project [folder filename start]
  (seed-project folder "The public function reading accepts an integer." filename
    (+ "(defn reading [x] " start ")\n") "Seed reading task"))

(defn fixture-model [filename start]
  (setv module (. (Path filename) stem)
        test (+ "(import unittest " module " [reading]) (defclass Range [unittest.TestCase] "
                "(defn test-bounds [self] (.assertEqual self (list (map reading [-1 4 12])) [0 4 10])))"))
  (replay (public-plan filename) `(acceptance "test_range.hy" ~test)
          `(edits (replace ~filename ~(+ "(defn reading [x] " start ")") "(defn reading [x] (max 0 (min 10 x)))"))
          '(review "Both bounds and the interior are covered." 8)))

(defn clamp-oracle [filename]
  (setv module (. (Path filename) stem))
  [(+ "import unittest\nfrom " module " import reading\nclass Heldout(unittest.TestCase):\n"
      "    def test_full_interval(self):\n        for x in range(-37, 42):\n"
      "            self.assertEqual(reading(x), max(0, min(10, x)))\n")
   "heldout-inputs" 79])

(defn run-repair [folder pin goal provider prepare make-model oracle]
  (setv repo (/ folder "project") output (/ folder "run")
        begin (time.monotonic) allowance (CallBudget 8)
        backend (if provider "subscription" "fixture")
        delegate (or provider (make-model)))
  (prepare repo)
  (defn invoke [p prompt] (.reserve allowance) (delegate p prompt))
  (setv token (.set strategy-route pin))
  (try
    (setv report (experiment repo "main" None goal invoke output :backend backend :branch "candidate"))
    (finally (.reset strategy-route token)))
  (when (!= (.get report "status") "passed")
    (raise (ValueError (+ folder.name ": " (get report "error")))))
  ;; The independent oracle is introduced after publication. The coder never sees it.
  (setv verify (/ folder "holdout"))
  (git folder "clone" "--quiet" "--branch" "candidate" (str repo) (str verify))
  (setv [test-source count-key verified-count] (oracle))
  (.write-text (/ verify "test_heldout.py") test-source)
  (setv hidden (check-project verify ["test_heldout"]))
  (when (not (get hidden "passed")) (raise (ValueError (get hidden "log"))))
  (setv calls (get report "requests"))
  {"revision" (get report "strategy" "revision") "commit" (get report "commit")
   "backend" backend "goal" goal "calls" (len calls) "allowance" 8
   "stages" (lfor item calls (get item "stage"))
   "review" (get report "review") count-key verified-count
   "seconds" (- (time.monotonic) begin) "report" (str (/ output "report.json"))})

(defn exercise [folder pin filename start goal provider]
  (run-repair folder pin goal provider
    (fn [repo] (repair-project repo filename start))
    (fn [] (fixture-model filename start))
    (fn [] (clamp-oracle filename))))

(setv credit-goal "Apply each credit command ID at most once, even after other credits."
      credit-loop "  (setv total 0 history [])\n  (for [[command-id amount] commands]\n    (+= total amount)")

(defn credit-model []
  (replay `(milestone ~credit-goal ["credits.hy"] "Review the running balance after each command.")
    '(acceptance "test_credit_retry.hy"
       "(import unittest credits)\n(defclass Retry [unittest.TestCase]\n  (defn test_retry [self]\n    (.assertEqual self (credits.balances [[\"a\" 3] [\"a\" 3]]) [3 3])))\n")
    `(edits (replace "credits.hy" ~credit-loop
       "  (setv total 0 history [] seen (set))\n  (for [[command-id amount] commands]\n    (when (not (in command-id seen))\n      (.add seen command-id)\n      (+= total amount))"))
    '(review "Deduplication is by command ID, and every command still produces a balance." 8)))

(defn credit-oracle []
  (setv histories [[[ ["first" 8] ["next" 3] ["first" 8] ["last" 1]] [8 11 11 12]]
                   [[ ["left" 5] ["right" 5]] [5 10]]])
  [(+ "import unittest\nfrom credits import balances\nclass Heldout(unittest.TestCase):\n"
      "    def test_histories(self):\n"
      "        for commands, expected in " (json.dumps histories) ":\n"
      "            with self.subTest(commands=commands):\n"
      "                self.assertEqual(balances(commands), expected)\n")
   "heldout-histories" (len histories)])

(defn compare-stateful [out incumbent winner observations]
  (setv seed (/ out "heldout-seed"))
  (seed-project seed
    "balances(commands) accepts pairs of command ID and integer amount, and returns the balance after every command, starting from zero."
    "credits.hy" (+ "(defn balances [commands]\n" credit-loop "\n    (.append history total))\n  history)\n")
    "Seed credit retry task")
  (setv base (git seed "rev-parse" "refs/heads/main"))
  (defn prepare [repo]
    (init-project repo)
    (git repo "fetch" "--quiet" "--no-tags" (str (.resolve seed)) base)
    (git repo "checkout" "--quiet" "-B" "main" base))
  (defn trial [label rev]
    (setv row (run-repair (/ out label) (fn [] rev) credit-goal None
                prepare credit-model credit-oracle))
    (setv (get observations (+ "heldout/" rev.id)) [row])
    (get row "calls"))
  (setv old-calls (trial "heldout-incumbent" incumbent)
        new-calls (trial "heldout-successor" winner))
  (when (> new-calls old-calls)
    (raise (ValueError "The successor used more requests on the stateful holdout."))))

(setv queue-file "attempt_queue.hy"
      queue-original "(defn complete [pending job attempt]\n  (if (in job pending)\n    (do (del (get pending job)) True)\n    False))"
      queue-first "(defn complete [pending job attempt]\n  False)"
      queue-guard "(and (in job pending) (= (get pending job) attempt))"
      queue-rejection "The queue patch was rejected.")

(defn queue-suite [assertions]
  (+ "(import unittest)\n(import attempt_queue [enqueue cancel restart complete])\n"
     "(defclass QueueReplay [unittest.TestCase]\n  (defn test-completion [self]\n"
     "    (setv pending {})\n    (enqueue pending \"job\" \"cancelled\")\n"
     "    (cancel pending \"job\")\n    (enqueue pending \"job\" \"current\")\n"
     "    (setv pending (restart pending))\n" assertions "))\n"))

(defn queue-patch [old new]
  (hy.as-model `(edits (replace ~queue-file ~old ~new))))

(defn queue-edit! [checkout form]
  (setv path (/ checkout queue-file)
        pending (edits form checkout {queue-file (.read-text path)} ""))
  (.write-text path (get pending queue-file))
  checkout)

(defn queue-checks [checkout]
  {"acceptance" (check-project checkout ["test_queue_stale"])
   "regression" (check-project checkout ["test_queue_current"])})

(defn current-diagnostic? [text]
  (any (gfor line (.splitlines text)
    (and (.startswith (.strip line) "AssertionError:")
         (in "current attempt must complete" line)))))

(defn compare-queue-evidence [out]
  (setv out (.resolve out) seed (/ out "queue-seed"))
  (init-project seed)
  (.write-text (/ seed queue-file)
    (+ "(import json)\n(defn enqueue [pending job attempt] (setv (get pending job) attempt))\n"
       "(defn cancel [pending job] (.pop pending job None))\n"
       "(defn restart [pending] (json.loads (json.dumps pending)))\n" queue-original "\n"))
  (.write-text (/ seed "test_queue_stale.hy")
    (queue-suite (+ "    (.assertFalse self (complete pending \"job\" \"cancelled\"))\n"
                    "    (.assertEqual self pending {\"job\" \"current\"})")))
  (.write-text (/ seed "test_queue_current.hy")
    (queue-suite (+ "    (.assertTrue self (complete pending \"job\" \"current\") \"current attempt must complete\")\n"
                    "    (.assertEqual self pending {})")))
  (git seed "add" ".")
  (git seed "-c" "commit.gpgsign=false" "commit" "-qm" "Freeze queue replay and both suites")
  (setv seed-id (git seed "rev-parse" "HEAD") seed-checks (queue-checks seed))
  (when (not (and (= (get seed-checks "acceptance" "tests") 1)
                  (not (get seed-checks "acceptance" "passed"))
                  (get seed-checks "regression" "passed")))
    (raise (ValueError "The seed must fail stale completion but pass current completion.")))
  (queue-edit! seed (queue-patch queue-original queue-first))
  (git seed "add" queue-file)
  (git seed "-c" "commit.gpgsign=false" "commit" "-qm" "Freeze the shared first patch")
  (setv first-id (git seed "rev-parse" "HEAD") develop (library "develop")
        fixed (replay None None
                (queue-patch queue-first (+ "(defn complete [pending job attempt]\n  (if " queue-guard
                                           "\n    (do (del (get pending job)) True)\n    False))")) None)
        partial (replay None None
                  (queue-patch queue-first (+ "(defn complete [pending job attempt]\n  (when " queue-guard
                                             "\n    (del (get pending job)))\n  False)")) None))
  ;; Both arms call the same recorded dispatch rule; only the evidence differs.
  (defn provider [settings prompt]
    ((if (current-diagnostic? prompt) fixed partial) settings prompt))
  (defn arm [label directed]
    (setv folder (/ out label) first (/ folder "first") final (/ folder "final")
          receipts {} prompts [] deliveries [])
    (.mkdir folder)
    (for [checkout [first final]]
      (git folder "clone" "--quiet" (str seed) (str checkout)))
    (defn judge [checkout]
      (setv checks (queue-checks checkout) (get receipts checkout) checks
            stale (get checks "acceptance") current (get checks "regression")
            expect-current-pass (and directed (= checkout final)))
      (when (not (and (= (get stale "tests") (get current "tests") 1)
                      (get stale "passed")
                      (= (get current "passed") expect-current-pass)
                      (or expect-current-pass (current-diagnostic? (get current "log")))))
        (raise (ValueError f"{label}: unexpected queue suite results on the {checkout.name} patch.")))
      (when (not expect-current-pass)
        (if directed (get current "log") queue-rejection)))
    (defn edit [_ evidence]
      (setv prompt (+ "Queue evidence fixture\nReturn (edits ...) for the queue completion contract.\n" evidence))
      (.append prompts prompt)
      (when directed (.append deliveries evidence))
      (queue-edit! final (hy.read (get (provider policy prompt) "source"))))
    (setv completed (try (develop first judge edit 1)
      (except [error ValueError]
        (when (!= (str error) (+ "Edit budget exhausted: " queue-rejection)) (raise))
        None)))
    (when (!= completed (if directed final None))
      (raise (ValueError (+ label ": unexpected result after one edit."))))
    {"seed" seed-id "first-commit" first-id
     "first-checkout" (str first) "final-checkout" (str final)
     "first-checks" (get receipts first) "final-checks" (get receipts final)
     "first-regression-log" (get receipts first "regression" "log")
     "edit-prompt" (get prompts 0) "edit-attempts" (len prompts)
     "directed-diagnostic-deliveries" deliveries
     "test-runs" (sum (map len (.values receipts)))})
  {"seed-checks" seed-checks "directed" (arm "directed" True) "generic" (arm "generic" False)})

(defn study [out provider * [stateful False] [queue-evidence False]]
  (when (and queue-evidence (is-not provider None))
    (raise (ValueError "The queue evidence comparison is fixture-only.")))
  (when (and stateful (not (is provider None)))
    (raise (ValueError "The stateful holdout is fixture-only.")))
  (.mkdir out :parents True :exist-ok False)
  (setv db (open-store (str (/ out "space.sqlite3"))) observations {} history []
        base-source (.read-text (/ root "fixtures" "project-strategy-baseline.arti")) caps (dict.fromkeys strategy-ops (fn [#* _] None))
        space (Space db caps) incumbent (.commit space (read-prog base-source))
        cache {} splits {"search" [["value.hy" "x" familiar]]
                         "fresh" [["value.hy" "(min 10 x)" familiar] ["reading.hy" "(max 0 x)" unfamiliar]]
                         "gate" [["reading.hy" "x" familiar]]})
  (defn score [rev split]
    (setv key #(rev.id split))
    (when (not (in key cache))
      (setv results [])
      (for [[index [filename start goal]] (enumerate (get splits split))]
        (setv folder (/ out (+ split "-" (cut rev.id 0 10) "-" (str index))))
        (.append results (exercise folder (fn [] rev) filename start goal None)))
      (setv (get observations (+ split "/" rev.id)) results
            (get cache key) (- (sum (gfor trial results (get trial "calls"))))))
    (get cache key))
  (defn gate [rev]
    (score rev "gate")
    True)
  (.authorize space "project" "develop" "independent-reading-v1" gate)
  (defn activate [old winner]
    (.activate space "project" winner old.id))
  (defn active [] (.active space "project" "develop"))
  (defn judge [rev]
    (when (<= (score rev "search") (score incumbent "search"))
      {"goal" familiar "baseline-calls" (- (score incumbent "search"))
       "verified-milestone" (source-of (public-plan "value.hy"))}))
  (defn edit [rev evidence]
    (setv reply (if provider
      (ask run "edit"
        (+ "Return one (edits (edit-form \"project-strategy.arti\" (template-edit (select!) new-form))). The pattern matches the unique bare (select!) call; new-form is its literal replacement. "
           "For the replacement, the checked selection vocabulary is (if test then else), (quote datum), (goal), (= a b), "
           "(contains? files \"value.hy\"), (select!) and (select! (quote (milestone ...))). The variable files is already bound. "
           "Use the quoted milestone from evidence only when the goal exactly matches the evidence and value.hy is present. "
           "There is no and operator: nest the tests as (if goal-matches (if file-present use-milestone (select!)) (select!)). "
           "Replace those placeholders with the actual expressions. Preserve acceptance, regression and review. "
           "If last-attempt contains a validation error, use it to correct the proposal.")
        {"evidence" evidence "sources" {name rev.source} "last-attempt" (cut history -1 None)})
      (fixture-successor rev))
      proposal (source-of reply)
      scratch (/ out "proposal"))
    ;; The same checked editor acts on Git files and stored revisions.
    (.mkdir scratch :exist-ok True)
    (.write-text (/ scratch name) rev.source)
    (try
      (setv pending (edits reply scratch {name rev.source} ""))
      (when (not (in name pending))
        (raise (ValueError f"Expected an edit to {name}.")))
      (setv candidate (.commit space (read-prog (get pending name)) rev))
      (except [error ValueError]
        (.append history {"base" rev.id "error" (cut (str error) 0 512)
                          "edit" (cut proposal 0 4096)})
        (return rev)))
    (.append history {"base" rev.id "candidate" candidate.id "edit" proposal})
    candidate)
  (try
    (.activate space "project" incumbent None)
    (setv journal (when provider (Journal provider (/ out "development.sqlite3") "subscription"))
          run {:invoke journal :report {"requests" [] "identity" "researcher@progp.test"}}
          evolve (library "evolve-project")
          [winner search fresh] (evolve incumbent (library "develop") (library "discover") judge edit
                                  (fn [rev] (score rev "search")) (fn [rev] (score rev "fresh")) activate)
          next-job (exercise (/ out "after-activation") active "value.hy" "(max x 0)" familiar provider))
    (when (or (= winner.id incumbent.id) (!= (get next-job "revision") winner.id))
      (raise (ValueError "An improved active strategy must handle the next job.")))
    (when stateful
      ;; Compare actual request counts, not fixture runtimes.
      (when (<= (score winner "search") (score incumbent "search"))
        (raise (ValueError "The successor did not save a request on the familiar task.")))
      (compare-stateful out incumbent winner observations))
    (setv report {"incumbent" incumbent.id "winner" winner.id "next" next-job "edits" history
                  "benchmarks" observations "confirmed" (lfor row fresh [(. (get row "value") id) (get row "result")])})
    (when queue-evidence
      (setv (get report "queue-evidence") (compare-queue-evidence out)))
    (.write-text (/ out "report.json") (+ (json.dumps report :indent 2) "\n"))
    report
    (finally (.close db))))

(defn main []
  (setv cli (argparse.ArgumentParser :description __doc__) modes (.add-mutually-exclusive-group cli :required True))
  (.add-argument modes "--fixture" :action "store_true")
  (.add-argument modes "--live" :action "store_true")
  (.add-argument cli "--out" :type Path :required True)
  (setv args (.parse-args cli) out (.resolve args.out) old (.get os.environ "XDG_STATE_HOME") old-effort (get policy "effort"))
  (try
    (setv (get os.environ "XDG_STATE_HOME") (str (/ out "state")) (get policy "effort") "high" provider None)
    (when args.live (import subscription [subscription-client]) (setv provider (subscription-client :prompt_limit None)))
    (setv report (study out provider))
    (print "Deployed" (get report "winner") "and verified" (get report "next" "report"))
    (finally
      (setv (get policy "effort") old-effort)
      (if (is old None) (.pop os.environ "XDG_STATE_HOME" None) (setv (get os.environ "XDG_STATE_HOME") old)))))

(when (= __name__ "__main__") (main))
