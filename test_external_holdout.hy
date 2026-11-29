(import inspect json subprocess sysconfig time unittest)
(import pathlib [Path])
(import tempfile [TemporaryDirectory])
(import unittest.mock [patch])
(import git_publish [git])
(import project_agent [digest])
(import project_fixture [check-fixture])
(import project_trials :as trials)

(defclass TrialCheckout [unittest.TestCase]
  (defn setUp [self]
    (setv tmp (TemporaryDirectory))
    (.addCleanup self tmp.cleanup)
    (setv self.repo (/ (Path tmp.name) "trial")
          self.task (get (trials.tasks) 0)
          self.base (trials.seed self.repo self.task))
    (.write-text (/ self.repo (get self.task "file"))
                 (+ (get self.task "after") "\n") :encoding "utf-8")
    (git self.repo "add" "--" (get self.task "file"))
    (git self.repo "-c" "user.name=Benchmark" "-c" "user.email=fixture@progp.test"
         "-c" "commit.gpgsign=false" "commit" "-qm" "Repair event deduplication")
    (setv self.commit (git self.repo "rev-parse" "HEAD")))

  (defn published-row [self]
    {"status" "published" "branch" "main" "commit" self.commit "public_seconds" 0}))

(defclass FixturePreflight [TrialCheckout]
  (defn test_published_checkout_passes_existing_holdout [self]
    (setv row (.published-row self))
    (.assertNotEqual self self.base self.commit)
    (with [(patch "project_trials.check_project" :side-effect check-fixture)]
      (trials.verify self.repo self.task row (time.monotonic)))
    (.assertEqual self (get row "status") "passed" (repr row))))

;; Run the checked value protocol on the generated fixture in the enclosing test CI.
;; The runtime's normal entry uses its OS-isolated child. This fixture exercises
;; the same argument transport, native value runner, and host-owned assertions.
(defn generated-transport [checkout modules program arguments * [request None] [deadline None]]
  (when (!= [modules arguments] [["events"] ["events" "unique_events"]])
    (raise (AssertionError "This fixture supports only the generated deduplication task.")))
  (setv child (subprocess.run
    [(/ (Path (sysconfig.get-path "scripts")) "python3") "-B" "-c" "import hy, sys; hy.eval(hy.read(sys.argv.pop(1)), globals())" program #* arguments]
    :cwd checkout :input request :stdout subprocess.PIPE :stderr subprocess.STDOUT
    :encoding "utf-8" :errors "replace" :timeout 10))
  (when (!= child.returncode 0)
    (raise (AssertionError (+ "Generated protocol fixture failed: " (cut child.stdout -500 None)))))
  [child.returncode child.stdout])

(defclass ExternalHoldout [TrialCheckout]
  (defn test_trusted_verdict_uses_the_pinned_suite_and_case_list [self]
    (.assertIn self "external_holdout" (. (inspect.signature trials.verify) parameters)
               "verify must accept an optional host-controlled external_holdout pin")
    (setv good [{"id" "first-occurrence" "args" [[4 2 4 3 2]] "expected" [4 2 3]}
                {"id" "empty" "args" [[]] "expected" []}
                {"id" "repeated-id" "args" [[7 7]] "expected" [7]}])

    (defn pin-suite [cases ids]
      (setv suite (json.dumps {"module" "events" "function" "unique_events" "cases" cases}
                             :sort-keys True))
      {"commit" self.commit "suite" suite "suite_sha256" (digest suite) "case_ids" ids})

    (defn evaluate [pin status]
      (setv row (.published-row self))
      (with [(patch "project_ci._run_sandbox" :side-effect generated-transport)]
        (trials.verify self.repo self.task row (time.monotonic) :external-holdout pin))
      (.assertEqual self (get row "status") status (repr row))
      row)

    (defn check-record [row pin passing]
      (setv report (.get row "holdout"))
      (.assertIsInstance self report dict)
      (.assertEqual self (.get report "commit") self.commit)
      (.assertEqual self (.get report "suite_sha256") (get pin "suite_sha256"))
      (.assertCountEqual self (.get report "executed_case_ids" []) (get pin "case_ids"))
      (.assertEqual self (.get report "passed_count") passing))

    (for [total [1 2 3]]
      (with [(.subTest self :total total)]
        (setv cases (cut good None total)
              pin (pin-suite cases (lfor case cases (get case "id"))))
        (check-record (evaluate pin "passed") pin total)))

    (setv bad (| (get good 0) {"expected" [4 2 4 3 2]})
          failed (pin-suite [bad (get good 1)] ["first-occurrence" "empty"]))
    (check-record (evaluate failed "holdout-failed") failed 1)

    (setv incomplete (pin-suite (cut good None 2) ["first-occurrence" "empty" "repeated-id"]))
    (evaluate incomplete "evaluation-error")))