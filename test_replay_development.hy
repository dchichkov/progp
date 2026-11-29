(import os sqlite3 unittest)
(import contextlib [closing])
(import pathlib [Path])
(import tempfile [TemporaryDirectory])
(import unittest.mock [patch])

(import project_agent)
(import git_publish [git])
(import live_project [contracts fixture-model holdouts pure seed-project])
(import prog_eval [compile-prog read-prog])
(import request_replay [open-cassette])


(defn simulate-check [checkout modules]
  ;; Simulate only these two CI suites. Never import or run checkout test code.
  (assert (in modules [["test_base"] ["test_contract"]]) "Unexpected CI suite")
  (setv module (get modules 0))
  (assert (.is-file (/ checkout (+ module ".hy"))) "Missing CI test file")
  (setv form (read-prog (.read-text (/ checkout "skill.arti") :encoding "utf-8"))
        skill (compile-prog form pure)
        passed (if (= module "test_base")
                 (= (list (cut form 0 3)) ['defprog 'clamp '[x]])
                 (all (gfor [x expected] (get holdouts "clamp")
                        (let [actual (skill x)]
                          (and (is (type actual) int) (= actual expected)))))))
  {"tests" 1 "code" (if passed 0 1) "passed" passed "failed" (not passed)
   "log" (+ "Simulated " module (if passed ": passed" ": failed"))})


(defn request-stages [report]
  (lfor request (get report "requests") (get request "stage")))


(defclass ReplayDevelopmentTests [unittest.TestCase]
  (defn test_development_replays_the_verified_patch [self]
    (with [folder (TemporaryDirectory)]
      (setv work (.resolve (Path folder))
            repo (/ work "project")
            cassette (/ work "requests.sqlite3")
            actor "replay-development@progp.test"
            [goal body inputs outputs] (get contracts "clamp"))
      (with [(patch.dict os.environ {"XDG_STATE_HOME" (str (/ work "state"))
                                     "GIT_CONFIG_GLOBAL" os.devnull
                                     "GIT_CONFIG_NOSYSTEM" "1"})]
        (seed-project repo "clamp" goal)
        (setv base (git repo "rev-parse" "HEAD"))

        (defn run [label target provider [branch None]]
          ;; Keep the checked development strategy, Git, and journal real.
          (with [ci (patch.object project_agent "check_project" :side_effect simulate-check)]
            (setv report (project_agent.experiment repo base None target provider (/ work label)
                            :actor actor :backend "fixture" :branch branch)))
          [report (lfor call ci.call_args_list (get call.args 1))])

        (setv fixture (fixture-model goal body inputs outputs)
              [recorded record-checks] (run "record" goal (open-cassette cassette "record" fixture)
                                           "candidate-record"))
        (.assertEqual self "passed" (get recorded "status") recorded)
        (setv original (.read-bytes cassette)
              [replayed replay-checks] (run "replay" goal (open-cassette cassette "replay")
                                           "candidate-replay"))

        (for [[label report checks] [["record" recorded record-checks]
                                      ["replay" replayed replay-checks]]]
          (with [(.subTest self :mode label)]
            (.assertEqual self "passed" (get report "status") report)
            (.assertEqual self base (get report "base"))
            (.assertEqual self actor (get report "identity"))
            (.assertEqual self ["plan" "test" "edit" "review"] (request-stages report))
            (.assertEqual self [["test_base"] ["test_contract"] ["test_contract"] ["test_base"]] checks)
            (.assertTrue self (get report "baseline" "passed"))
            (.assertTrue self (get report "red" "failed"))
            (.assertFalse self (get report "red" "passed"))
            (.assertEqual self 1 (len (get report "attempts")))
            (.assertTrue self (get report "attempts" 0 "acceptance" "passed"))
            (.assertTrue self (get report "attempts" 0 "regressions" "passed"))
            (.assertCountEqual self ["skill.arti" "test_contract.hy"] (get report "changed_paths"))

            (setv tip (git repo "rev-parse" (+ "refs/heads/candidate-" label))
                  journal (/ work label "activity.sqlite3"))
            (.assertEqual self (get report "commit") tip)
            (.assertEqual self base (git repo "rev-parse" (+ tip "^")))
            (.assertTrue self (.is-file journal))
            (with [db (closing (sqlite3.connect journal))]
              (.assertEqual self ["baseline-ci" "reproduce" "acceptance-ci" "regression-ci"]
                (lfor [stage] (.execute db "SELECT stage FROM project_checks ORDER BY rowid") stage)))))

        (.assertEqual self (get recorded "patch_sha256") (get replayed "patch_sha256"))
        (.assertEqual self (.read-bytes (/ work "record" "change.patch"))
                          (.read-bytes (/ work "replay" "change.patch")))

        (setv [miss miss-checks] (run "miss" (+ goal " Explain the bounds.")
                                     (open-cassette cassette "replay")))
        (.assertEqual self "failed" (get miss "status") miss)
        (.assertRegex self (get miss "error") "(?i)replay miss")
        (.assertEqual self ["plan"] (request-stages miss))
        (.assertEqual self [["test_base"]] miss-checks)
        (.assertFalse self (.exists (/ work "miss" "change.patch")))
        (.assertEqual self original (.read-bytes cassette))
        (.assertEqual self base (git repo "rev-parse" "HEAD"))
        (.assertEqual self "" (git repo "status" "--porcelain"))))))
