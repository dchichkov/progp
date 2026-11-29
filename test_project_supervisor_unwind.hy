(import inspect json unittest)
(import pathlib [Path])
(import tempfile [TemporaryDirectory])
(import unittest.mock [patch])
(import proc project_agent)
(import project_fixture [check-fixture])
(import test_project_baseline_request [git baseline-file baseline-test source-file baseline-request-id])

(defn pinned-project [case]
  (setv tmp (TemporaryDirectory))
  (.addCleanup case tmp.cleanup)
  (setv folder (Path tmp.name) root (/ folder "repo") out (/ folder "run"))
  (.mkdir root)
  (git root "init" "-q")
  (git root "config" "user.name" "Fixture Author")
  (git root "config" "user.email" "fixture@progp.test")
  (.write-text (/ root source-file) "(defn total [left right] (- left right))\n")
  (.write-text (/ root baseline-file) baseline-test)
  (.write-text (/ root "GUIDELINES.md") "Judge the arithmetic repair in one sentence.\n")
  (git root "add" "--all")
  (git root "-c" "commit.gpgsign=false" "commit" "-qm" "Pin subtraction and its zero regression")
  (setv base (.strip (git root "rev-parse" "HEAD")) provider-calls []
        checker (patch "project_agent.check_project" :side-effect check-fixture)
        ci (.start checker))
  (.addCleanup case checker.stop)
  (defn invoke [#* args #** kwargs]
    (.append provider-calls args)
    (raise (AssertionError "Unexpected provider call before baseline authorization")))
  (.assertIn case "supervisor" (. (inspect.signature project_agent.experiment) parameters))
  (defn run [supervisor]
    (project_agent.experiment root base ["GUIDELINES.md"] "Make total add both operands." invoke out :supervisor supervisor))
  #(run provider-calls ci out))

(defn stop-at-baseline [case seen error]
  (fn [process]
    (.append seen #(process (baseline-request-id case process)))
    (raise error)))

(defn reported-error [case out]
  (setv path (/ out "report.json"))
  (.assertTrue case (.is-file path))
  (setv report (json.loads (.read-text path)))
  (.assertIn case "error" report)
  (get report "error"))

(defclass FixturePreflight [unittest.TestCase]
  (defn test_handled_error_is_reported [self]
    (setv [run calls ci out] (pinned-project self)
          seen [] error (ValueError "Declined pinned baseline"))
    (run (stop-at-baseline self seen error))
    (.assertEqual self (len seen) 1)
    (.assertEqual self (reported-error self out) (str error))
    (.assertEqual self calls [])
    (.assertEqual self ci.call_count 0)))

(defclass SupervisorBoundary [unittest.TestCase]
  (defn check-unwind [self error]
    (setv [run calls ci out] (pinned-project self) seen [] delivered None)
    (try
      (run (stop-at-baseline self seen error))
      (except [caught Exception] (setv delivered caught)))
    (.assertEqual self (len seen) 1)
    (setv [process ident] (get seen 0))
    (.assertEqual self (.get (proc.observe process) "status") "cancelled")
    (.assertEqual self calls [])
    (.assertEqual self ci.call_count 0)
    (with [(.assertRaises self ValueError)]
      (proc.reply! process ident "run"))
    (.assertEqual self calls [])
    (.assertEqual self ci.call_count 0)
    (.assertIs self delivered error))

  (defn test_supervisor_type_error [self]
    (.check-unwind self (TypeError "Owner stopped before authorization")))

  (defn test_supervisor_syntax_error [self]
    (.check-unwind self (SyntaxError "Owner stopped before authorization")))

  (defn test_invalid_program_keeps_strategy_diagnostic [self]
    (setv [run calls ci out] (pinned-project self) seen []
          malformed (project_agent.read-prog "(defprog develop [files] (undefined-capability files))"))
    (with [(patch "project_agent.read_prog" :return_value malformed)]
      (run (stop-at-baseline self seen (ValueError "Unexpected baseline wait"))))
    (.assertEqual self seen [])
    (.assertEqual self calls [])
    (.assertEqual self ci.call_count 0)
    (.assertEqual self (reported-error self out) "Unbound name: undefined-capability")))

(defclass CompilerBoundary [unittest.TestCase]
  (defn test_parser_syntax_error_keeps_the_strategy_diagnostic [self]
    (setv [run calls ci out] (pinned-project self))
    (with [(patch "project_agent.read_prog" :side-effect (SyntaxError "invalid checked syntax"))]
      (run None))
    (.assertEqual self calls [])
    (.assertEqual self ci.call_count 0)
    (.assertEqual self (reported-error self out) "Invalid project strategy: invalid checked syntax")))
