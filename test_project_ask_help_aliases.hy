(import unittest)
(import functools [wraps])
(import types [SimpleNamespace])
(import unittest.mock [patch])
(import project_agent)
(import project_fixture [replay])
(import test_project_operation_grants [run-repair])

(defn pinned-turn [case alias operation request]
  (setv prompts []
        experiment project_agent.experiment
        original-ask project_agent.ask
        original-bindings project_agent.milestone-bindings
        strategy (+ "(defprog develop [files] (baseline! files) (select!) ("
                    alias " \"operation-called\") (review! (do (prove-gap!) (verified-patch!))))"))
  (defn bindings []
    (setv granted (original-bindings))
    (setv (get granted alias) operation)
    granted)
  (defn recorded-experiment [root base documents claim provider out #** options]
    (setv first-reply (replay request request request request))
    (defn [(wraps provider)] recorded [#* args #** kwargs]
      (setv first? (not prompts))
      (.append prompts (repr #(args kwargs)))
      ((if first? first-reply provider) #* args #** kwargs))
    (experiment root base documents claim recorded out #** options))
  (defn observe-ask [run stage contract context #** options]
    (setv reply (original-ask run stage contract context #** options))
    (when (= stage "plan")
      (.assertNotEqual case reply request
        "project_agent.ask must handle the contextual request instead of returning it as a milestone.")
      (.assertGreaterEqual case (len prompts) 2
        "The contextual request must lead to a second provider call."))
    reply)
  (with [route (patch.object project_agent "strategy_route" :wraps project_agent.strategy-route)
         _bindings (patch.object project_agent "milestone_bindings" :new bindings)
         _experiment (patch.object project_agent "experiment" :new recorded-experiment)
         _ask (patch.object project_agent "ask" :new observe-ask)]
    (setv route.get.return-value
      (fn [] (SimpleNamespace :source strategy :id (project_agent.digest strategy))))
    (try
      ;; The shared fixture runs real baseline, red and green checks and verifies publication.
      (run-repair case False False)
      (except [error AssertionError] (raise))
      (except [error Exception]
        (.fail case (+ "The recorded project turn did not finish after " (str request) ": " (str error))))))
  (.assertGreaterEqual case (len prompts) 2)
  (get prompts 1))

(defn observe-turns [case aliases request]
  (setv calls [])
  (defn fixture-grant-witness [value]
    (.append calls value)
    0)
  (setv replies (lfor alias aliases (pinned-turn case alias fixture-grant-witness request)))
  (.assertEqual case calls (lfor alias aliases "operation-called")
    "Each pinned strategy must actually call the same operation through its own alias.")
  replies)

(defclass FixturePreflight [unittest.TestCase]
  (defn test_pinned_alias_and_recorded_context_round_trip [self]
    (observe-turns self ["fixture-copper-op"] '(context-read "documents" "GUIDELINES.md" 1 1))))

(defclass ProjectAskHelpAliases [unittest.TestCase]
  (defn test_bare_help_lists_the_callable_alias_of_each_pinned_turn [self]
    (setv copper "fixture-copper-op" indigo "fixture-indigo-op"
          [before after] (observe-turns self [copper indigo] '(help)))
    (for [[prompt current retired] [[before copper indigo] [after indigo copper]]]
      ;; This callable is granted but not mentioned in the fixture strategy's source.
      (.assertIn self "submitted-plan?" prompt)
      (.assertIn self current prompt "Bare help must show the alias granted to this turn.")
      (.assertNotIn self retired prompt)
      (.assertNotIn self "fixture-grant-witness" prompt))))
