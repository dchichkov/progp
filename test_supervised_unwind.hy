(import unittest proc)
(import prog_eval [compile-prog read-prog])

(defn drive-baseline [case calls retained answer]
  (defn baseline [decision]
    (.append calls decision)
    "passed")
  (setv program (compile-prog
    (read-prog "(defprog repair [] (baseline (authorize \"baseline-ci\" \"run\")))")
    {"authorize" proc.AuthorizationNeed "baseline" baseline}))
  (defn supervise [process]
    (setv view (proc.observe process))
    (.assertEqual case (.get view "status") "waiting")
    (setv request (get view "request"))
    (.assertEqual case (.get request "name") "baseline-ci")
    (.assertIn case "id" request)
    (setv ident (get request "id"))
    (.append retained [process ident])
    (.assertEqual case calls [])
    (answer process ident))
  (proc.run-supervised program [] :supervisor supervise))

(defclass FixturePreflight [unittest.TestCase]
  (defn test_authorized_reply_runs_baseline_once [self]
    (setv calls [] retained [])
    (.assertEqual self (drive-baseline self calls retained
      (fn [process ident] (proc.reply! process ident "run"))) "passed")
    (.assertEqual self (len retained) 1)
    (.assertEqual self calls ["run"])))

(defclass SupervisedUnwind [unittest.TestCase]
  (defn assert-retired [self calls retained]
    (.assertEqual self calls [])
    (.assertEqual self (len retained) 1)
    (setv [process ident] (get retained 0)
          rejection (try
            (proc.reply! process ident "run")
            None
            (except [err Exception] err)))
    (.assertIsInstance self rejection ValueError "A reply to the abandoned authorization must be rejected as stale")
    (.assertEqual self calls [])
    (.assertEqual self (.get (proc.observe process) "status") "cancelled"))

  (defn test_unanswered_return_retires_request [self]
    (setv calls [] retained [])
    (with [(.assertRaisesRegex self RuntimeError "Supervisor returned without answering the authorization request")]
      (drive-baseline self calls retained (fn [process ident] None)))
    (.assert-retired self calls retained))

  (defn test_supervisor_exception_retires_request_without_replacing_error [self]
    (setv calls [] retained [] original (LookupError "supervisor stopped"))
    (with [caught (.assertRaises self LookupError)]
      (drive-baseline self calls retained (fn [process ident] (raise original))))
    (.assertIs self caught.exception original)
    (.assert-retired self calls retained)))
