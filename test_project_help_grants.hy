(import unittest)
(import types [SimpleNamespace])
(import unittest.mock [patch])
(import project_agent)
(import test_project_operation_grants [run-repair])

(defn observe-grants [case aliases ask-help]
  (setv original project_agent.milestone-bindings
        targets [] observations [])
  (defn witness [phase value]
    (when (= phase "interface")
      (.assertTrue case (callable value) "The checked strategy must grant callable help."))
    (.append observations [phase value activity.call_count])
    0)
  (defn bindings []
    (setv granted (original) target (get granted "reviewed"))
    (.append targets target)
    (for [alias aliases] (setv (get granted alias) target))
    (setv (get granted "grant-witness") witness)
    granted)
  (setv strategy (+ "(defprog develop [files] (grant-witness \"before\" "
                    (get aliases 0) ") "
                    (if ask-help
                        "(grant-witness \"interface\" help) (grant-witness \"names\" (help)) "
                        "(grant-witness \"interface\" grant-witness) (grant-witness \"names\" \"fixture\") ")
                    "(baseline! files) (select!) (review! (do (prove-gap!) (verified-patch!))))"))
  ;; run-repair uses the real project entry point and the opt-in fixture checker.
  (with [route (patch.object project_agent "strategy_route" :wraps project_agent.strategy-route)]
    (with [_ (patch.object project_agent "milestone_bindings" :side-effect bindings)]
      (with [activity (patch.object project_agent "record_step" :wraps project_agent.record-step)]
        (setv route.get.return-value (fn [] (SimpleNamespace :source strategy :id None)))
        (try
          (run-repair case False False)
          (except [error Exception]
            (when ask-help
              (.assertIn case "interface" (lfor item observations (get item 0))
                (+ "The checked project strategy could not resolve help: " (str error))))
            (.fail case (+ "Project strategy did not finish: " (str error))))))))
  (.assertEqual case (lfor item observations (get item 0)) ["before" "interface" "names"])
  (.assertTrue case (any (gfor target targets (is target (get observations 0 1))))
    "The strategy must receive an alias of the real reviewed binding.")
  (.assertEqual case (get observations 0 2) (get observations 2 2)
    "Inspecting grants must not start a project step.")
  (get observations 2 1))

(defclass FixturePreflight [unittest.TestCase]
  (defn test_checked_strategy_can_observe_an_aliased_binding [self]
    (.assertEqual self (observe-grants self ["review-old" "review-retired"] False) "fixture")))

(defclass ProjectHelpGrants [unittest.TestCase]
  (defn test_help_tracks_effective_grants [self]
    (setv before (observe-grants self ["review-old" "review-retired"] True)
          after (observe-grants self ["review-renamed"] True))
    (for [names [before after]]
      (.assertIsInstance self names #(list tuple set frozenset dict))
      (for [name names] (.assertIsInstance self name str))
      (for [name ["baseline!" "select!" "prove-gap!" "verified-patch!" "review!"]]
        (.assertIn self name names))
      (for [host-only ["publish-patch" "check-project"]]
        (.assertNotIn self host-only names)))
    (.assertEqual self (- (set before) (set after)) #{"review-old" "review-retired"})
    (.assertEqual self (- (set after) (set before)) #{"review-renamed"})))
