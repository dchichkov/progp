(import inspect json subprocess unittest)
(import functools [wraps])
(import pathlib [Path])
(import tempfile [TemporaryDirectory])
(import threading [current-thread])
(import unittest.mock [patch])
(import proc project_agent)
(import project_fixture [check-fixture replay])
(import test_project_baseline_request [git source-file baseline-file baseline-test acceptance-file acceptance-test])

(setv operations ["prove-gap!" "verified-patch!"])

(defn run-repair [case opt-in decline]
  (with [folder (TemporaryDirectory)]
    (setv root (/ (Path folder) "repo") out (/ (Path folder) "run")
          claim "Make total add both operands." owner (current-thread)
          visits [] calls [])
    (.mkdir root)
    (git root "init" "-q")
    (git root "config" "user.name" "Fixture Author")
    (git root "config" "user.email" "fixture@progp.test")
    (.write-text (/ root source-file) (+ ";; " root.parent.name "\n(defn total [left right] (- left right))\n"))
    (.write-text (/ root baseline-file) baseline-test)
    (.write-text (/ root "GUIDELINES.md") "Return one sentence grounded in a specific detail, followed by a score from 1 to 10.\n")
    (git root "add" "--all")
    (git root "-c" "commit.gpgsign=false" "commit" "-qm" "Pin arithmetic fixture")
    (setv base (.strip (git root "rev-parse" "HEAD"))
          provider (replay `(milestone ~claim [~source-file] "Cover negative operands.")
                           `(acceptance ~acceptance-file ~acceptance-test)
                           `(edits (replace ~source-file "(- left right)" "(+ left right)"))
                           '(review "Addition implements the specified two-operand rule." 8)))
    (defn [(wraps provider)] invoke [#* args #** kwargs]
      (.append calls None)
      (provider #* args #** kwargs))
    (with [ci (patch "project_agent.check_project" :side-effect check-fixture)]
      (defn answer [process]
        (.assertIs case (current-thread) owner)
        (setv view (proc.observe process) req (.get view "request"))
        (.assertEqual case (.get view "status") "waiting" view)
        (.assertIsInstance case req dict view)
        (setv ident (or (.get req "id") (.get req "request-id") (.get view "request-id")))
        (.assertIsInstance case ident str view)
        (.assertTrue case ident view)
        (if (= (.get req "name") "baseline-ci")
            (setv op "baseline-ci")
            (do
              (setv matches (lfor name operations :if (in name (str req)) name))
              (.assertEqual case (len matches) 1 req)
              (setv op (get matches 0))
              (for [private [claim "(defn total" "Return one bare Lisp form"]]
                (.assertNotIn case private (str view)))))
        (.append visits [op process (len calls) ci.call_count])
        (if (and decline (= op "verified-patch!"))
            (proc.cancel! process ident)
            (proc.reply! process ident "run"))
        process)
      (project_agent.experiment root base ["GUIDELINES.md"] claim invoke out
        :branch "repair" :supervisor answer
        #** (if opt-in {"supervise_operations" operations} {}))
      (setv checks ci.call_count check-records (str ci.call_args_list)))
    (setv report (json.loads (.read-text (/ out "report.json")))
          ref "refs/heads/repair"
          published (subprocess.run ["git" "-C" (str root) "show-ref" "--verify" "--quiet" ref]))
    (if opt-in
        (do
          (setv names (lfor v visits (get v 0)))
          (.assertIn case names [operations ["baseline-ci" #* operations]] report)
          (for [v visits] (.assertIs case (get v 1) (get visits 0 1)))
          (setv [gap patch-wait] (cut visits -2 None))
          ;; Selection has happened, but no acceptance request yet. At the
          ;; second wait the real acceptance request and red CI have run.
          (.assertEqual case (get gap 2) 1)
          (.assertEqual case (get patch-wait 2) 2)
          (.assertGreater case (get gap 3) 0)
          (.assertGreater case (get patch-wait 3) (get gap 3))
          (.assertIn case (. (Path acceptance-file) stem) check-records))
        (.assertEqual case (lfor v visits (get v 0)) ["baseline-ci"]))
    (if decline
        (do
          (.assertEqual case (len calls) (get patch-wait 2))
          (.assertEqual case checks (get patch-wait 3))
          (.assertNotEqual case (.get report "status") "passed")
          (.assertEqual case published.returncode 1)
          (.assertFalse case (.exists (/ out "change.patch"))))
        (do
          (.assertEqual case (.get report "status") "passed" report)
          (.assertEqual case published.returncode 0)
          (.assertEqual case (.strip (git root "rev-parse" (+ ref "^"))) base)
          (.assertIn case "(+ left right)" (git root "show" (+ ref ":" source-file)))
          (.assertEqual case (len calls) 4)
          (when opt-in (.assertGreater case checks (get patch-wait 3)))))))

(defclass FixturePreflight [unittest.TestCase]
  (defn test_conventional_supervisor_visits_once_and_publishes [self]
    (run-repair self False False)))

(defclass OperationGrants [unittest.TestCase]
  (defn check-run [self decline]
    (.assertIn self "supervise_operations" (. (inspect.signature project_agent.experiment) parameters)
      "experiment needs an opt-in operation filter independent of the baseline supervisor")
    (run-repair self True decline))
  (defn test_allow_authoring_and_patch [self] (.check-run self False))
  (defn test_decline_patch_after_real_red_check [self] (.check-run self True)))