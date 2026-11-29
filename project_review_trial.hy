"""Run with `hy project_review_trial.hy OUT` to review a real fixture commit."""
(import argparse json os re)
(import operator [getitem lt])
(import pathlib [Path])
(import tempfile [TemporaryDirectory])
(import project_agent project_ci review_world)
(import git_publish [git])
(import live_project [contracts fixture-model require-proof seed-project])
(import prog_eval [compile-prog read-prog])
(import request_replay [open-cassette])
(import run_budget [allocate run-budget])

(setv publication-policy
  "(defprog publish? [patch review] (< 5 (get review \"score\")))")

(defn fixture-prompt [prompt]
  ;; Keep the CI reports intact. For fixture replay only, remove the temporary
  ;; directory from traceback frames and the clock reading from unittest output.
  (setv prompt (re.sub r"(File \x5c*\x22)/(?:[^/\x22\x5c\n]+/)+" r"\g<1>" prompt))
  (re.sub r"(Ran \d+ tests? in )\d+(?:\.\d+)?s" r"\g<1><elapsed>" prompt))

(defn check-commit [repo commit modules]
  (with [folder (TemporaryDirectory)]
    (setv checkout (/ (Path folder) "checkout"))
    (git repo "clone" "--quiet" "--no-checkout" (str repo) (str checkout))
    (git checkout "checkout" "--quiet" "--detach" commit)
    (project_ci.check-project checkout modules)))

(defn project-trial [out]
  (setv repo (/ out "project") cassette (/ out "requests.sqlite3")
        [goal body inputs outputs] (get contracts "clamp")
        actor "project-review-trial@progp.test" branch "candidate"
        checked (compile-prog (read-prog publication-policy) {"<" lt "get" getitem})
        decisions {})
  (seed-project repo "clamp" goal)
  (setv base (git repo "rev-parse" "HEAD"))

  (defn run [label target provider [publish None]]
    (defn decide [patch review]
      (setv verdict (checked patch review) (get decisions label) verdict)
      verdict)
    (defn invoke [policy prompt]
      (provider policy (fixture-prompt prompt)))
    (setv token (.set project_agent.review-policy decide))
    (try
      (project_agent.experiment repo base None target invoke (/ out label)
        :actor actor :backend "fixture" :branch publish)
      (finally (.reset project_agent.review-policy token))))

  (setv fixture (fixture-model goal body inputs outputs)
        recorded (run "record" goal (open-cassette cassette "record" fixture) branch))
  (require-proof (= (get recorded "status") "passed")
                 (+ "Record: " (.get recorded "error" "experiment failed")))
  (setv commit (get recorded "commit") attempt (get recorded "attempts" -1)
        patch-id (get recorded "patch_sha256")
        ci {"baseline-passed" (get recorded "baseline" "passed")
            "red-failed" (get recorded "red" "failed")
            "green-passed" (get attempt "acceptance" "passed")
            "regressions-passed" (get attempt "regressions" "passed")})
  (require-proof (and (all (.values ci))
                     (= commit (git repo "rev-parse" (+ "refs/heads/" branch)))
                     (= base (git repo "rev-parse" (+ commit "^"))))
                 "Expected red/green evidence and a published child of the pinned base.")
  (setv independent (check-commit repo commit ["test_base" (. (Path (get recorded "test")) stem)]))
  (require-proof (and (get independent "passed")
                     (= (get independent "tests") (+ (get recorded "baseline" "tests")
                                                      (get attempt "acceptance" "tests"))))
                 (+ "Independent CI did not verify the published commit: " (get independent "log")))
  (setv replay (open-cassette cassette "replay") replayed (run "replay" goal replay))
  (require-proof (and (= (get replayed "status") "passed")
                     (= (get replayed "base") base) (= (get replayed "patch_sha256") patch-id)
                     (= (get replayed "review") (get recorded "review")))
                 (+ "Replay: " (.get replayed "error" "did not reproduce the reviewed patch")))
  (setv miss (run "miss" (+ goal " Explain the bounds.") replay))
  (require-proof (and (= (get miss "status") "failed") (= (get miss "base") base)
                     (in "Replay miss" (.get miss "error" ""))
                     (= (lfor request (get miss "requests") (get request "stage")) ["plan"])
                     (= decisions {"record" True "replay" True}))
                 "Expected checked publication decisions and a changed-goal miss before review.")
  {"project" (| (dfor key ["base" "branch" "commit" "identity" "review" "patch_sha256"]
                       key (get recorded key))
                 {"ci" (| ci {"published" (dfor key ["passed" "tests"] key (get independent key))})})
   "publication" {"policy" publication-policy "decisions" decisions}
   "replay" {"status" (get replayed "status") "base" base "patch_sha256" patch-id
             "normalization" "Traceback directories and unittest elapsed time only"
             "miss" (dfor key ["goal" "status" "error"] key (get miss key))}})

(defn demo [out [recover False]]
  "Write and return OUT/receipt.json; opt in to review recovery with :recover True."
  (setv out (.resolve (Path out)) receipt {} old-state (.get os.environ "XDG_STATE_HOME"))
  (.mkdir out :parents True :exist-ok True)
  (try
    (setv (get os.environ "XDG_STATE_HOME") (str (/ out "state")))
    (with [parent (run-budget 100000 None)]
      (defn supply []
        (setv before (.snapshot parent))
        (with [child (allocate 60000)]
          (setv held (.snapshot parent))
          (.update receipt (project-trial out)))
        (setv local (.snapshot child) after (.snapshot parent)
              charge (get local "tokens-charged"))
        (require-proof (and (> charge 0)
                            (= charge (- (get after "tokens-charged") (get before "tokens-charged")))
                            (= charge (- (get before "tokens-left") (get after "tokens-left")))
                            (= (get local "tokens-reserved") 0)
                            (= (get before "tokens-reserved") (get after "tokens-reserved")))
                       "The child charge and released hold must reconcile with the parent.")
        (setv (get receipt "budget") {"usage" "estimated (fixture replies have no token counts)"
                                     "parent-before" before "parent-held" held
                                     "child" local "parent-after" after})
        (get receipt "project" "review" "score"))
      (setv world (review_world.demo supply :recover recover)))
    (finally
      (if (is old-state None)
        (.pop os.environ "XDG_STATE_HOME" None)
        (setv (get os.environ "XDG_STATE_HOME") old-state))))
  ;; Keep the chronology and process identities without repeating VM snapshots.
  (for [event (get world "events") :if (in "state" event)]
    (setv state (.pop event "state") (get event "process") (get state "id")))
  (setv (get receipt "world") world)
  (.write-text (/ out "receipt.json") (+ (json.dumps receipt :indent 2) "\n") :encoding "utf-8")
  receipt)

(defn main []
  (setv cli (argparse.ArgumentParser :description __doc__))
  (.add-argument cli "out" :type Path)
  (setv out (. (.parse-args cli) out))
  (demo out)
  (print (/ (.resolve out) "receipt.json")))

(when (= __name__ "__main__") (main))
