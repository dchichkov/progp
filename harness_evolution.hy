"Benchmark, develop and deploy the actual project strategy. All projects use ordinary Git and project CI."
(import argparse json os shutil time)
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
  (hy.as-model `(edits (edit-form ~name [3 2] (select!) ~select))))

(defn repair-project [folder filename start]
  (.mkdir folder :parents True)
  (git folder "init" "-q" "-b" "main")
  (git folder "config" "user.name" "Fixture")
  (git folder "config" "user.email" "fixture@progp.test")
  (for [[path text] (.items {"README.md" "The public function reading accepts an integer."
                            "GUIDELINES.md" "Review the change against its public contract."
                            "test_base.hy" "(import unittest) (defclass Base [unittest.TestCase] (defn test [self] (.assertTrue self True)))"
                            filename (+ "(defn reading [x] " start ")\n")})]
    (.write-text (/ folder path) text))
  (git folder "add" ".")
  (git folder "-c" "commit.gpgsign=false" "commit" "-qm" "Seed reading task"))

(defn fixture-model [filename start]
  (setv module (. (Path filename) stem)
        test (+ "(import unittest " module " [reading]) (defclass Range [unittest.TestCase] "
                "(defn test-bounds [self] (.assertEqual self (list (map reading [-1 4 12])) [0 4 10])))"))
  (replay (public-plan filename) `(acceptance "test_range.hy" ~test)
          `(edits (replace ~filename ~(+ "(defn reading [x] " start ")") "(defn reading [x] (max 0 (min 10 x)))"))
          '(review "Both bounds and the interior are covered." 8)))

(defn exercise [folder pin filename start goal provider]
  (setv repo (/ folder "project") output (/ folder "run")
        begin (time.monotonic) allowance (CallBudget 8)
        backend (if provider "subscription" "fixture")
        delegate (or provider (fixture-model filename start)))
  (repair-project repo filename start)
  (defn invoke [p prompt] (.reserve allowance) (delegate p prompt))
  (setv token (.set strategy-route pin))
  (try
    (setv report (experiment repo "main" None goal invoke output :backend backend :branch "candidate"))
    (finally (.reset strategy-route token)))
  (when (!= (.get report "status") "passed")
    (raise (ValueError (+ folder.name ": " (get report "error")))))
  ;; The independent oracle is introduced after publication. The coder never sees it.
  (setv verify (/ folder "holdout") module (. (Path filename) stem))
  (git folder "clone" "--quiet" "--branch" "candidate" (str repo) (str verify))
  (.write-text (/ verify "test_heldout.py")
    (+ "import unittest\nfrom " module " import reading\nclass Heldout(unittest.TestCase):\n"
       "    def test_full_interval(self):\n        for x in range(-37, 42):\n            self.assertEqual(reading(x), max(0, min(10, x)))\n"))
  (setv hidden (check-project verify ["test_heldout"]))
  (when (not (get hidden "passed")) (raise (ValueError (get hidden "log"))))
  (setv calls (get report "requests"))
  {"revision" (get report "strategy" "revision") "commit" (get report "commit")
   "backend" backend "goal" goal "calls" (len calls) "allowance" 8
   "stages" (lfor item calls (get item "stage"))
   "review" (get report "review") "heldout-inputs" 79
   "seconds" (- (time.monotonic) begin) "report" (str (/ output "report.json"))})

(defn study [out provider]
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
        (+ "Return one (edits (edit-form \"project-strategy.arti\" [3 2] (select!) new-form)). Old and new are literal Lisp expressions. "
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
    (setv report {"incumbent" incumbent.id "winner" winner.id "next" next-job "edits" history
                  "benchmarks" observations "confirmed" (lfor row fresh [(. (get row "value") id) (get row "result")])})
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
    (when args.live (import subscription [subscription-client]) (setv provider (subscription-client :prompt_limit 98304)))
    (setv report (study out provider))
    (print "Deployed" (get report "winner") "and verified" (get report "next" "report"))
    (finally
      (setv (get policy "effort") old-effort)
      (if (is old None) (.pop os.environ "XDG_STATE_HOME" None) (setv (get os.environ "XDG_STATE_HOME") old)))))

(when (= __name__ "__main__") (main))
