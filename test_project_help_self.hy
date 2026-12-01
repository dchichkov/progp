(import hy inspect unittest)
(import types [SimpleNamespace])
(import unittest.mock [patch])
(import project_agent)
(import test_project_operation_grants [run-repair])

(defn run-pinned-repair [case query-self]
  (setv source-a (+ ";; Revision A: preserve this comment and the final newline.\n"
                    "(defprog develop [files]\n"
                    "  (pin-witness \"before\" \"A\")\n"
                    "  (baseline! files)\n"
                    "  (pin-witness \"interface\" help)\n"
                    "  (pin-witness \"grants\" (help))\n"
                    (if query-self "  (pin-witness \"self\" (help \"self\"))\n" "")
                    "  (select!)\n"
                    "  (review! (do (prove-gap!) (verified-patch!))))\n")
        revision-a (SimpleNamespace :id "revision-a" :source source-a)
        revision-b (SimpleNamespace :id "revision-b" :source (+
          "(defprog develop [files] (pin-witness \"successor-ran\" \"B\") "
          "(baseline! files) (select!) (review! (do (prove-gap!) (verified-patch!))))\n"))
        active revision-a resolutions [] events [] observed {}
        original-bindings project_agent.milestone-bindings
        baseline-name (hy.mangle "baseline!")
        original-baseline (getattr project_agent baseline-name))
  (defn resolve []
    (.append resolutions active.id)
    active)
  (defn baseline [run files]
    (nonlocal active)
    (setv active revision-b)
    (.append events ["switch" active.id])
    (original-baseline run files))
  (defn witness [phase value]
    (.append events [phase active.id])
    (setv (get observed phase) value)
    (when (= phase "interface")
      (.assertTrue case (callable value) "The checked strategy must receive callable help.")
      (when query-self
        (try
          (.bind (inspect.signature value) "self")
          (except [TypeError]
            (.fail case "The granted help callable must accept the positional self query.")))))
    0)
  (defn bindings []
    (setv granted (original-bindings)
          (get granted "pin-witness") witness
          (get granted "pin-review-alias") (get granted "reviewed"))
    granted)
  ;; The shared repair fixture runs real inner tests, checks the red-to-green
  ;; repair, and verifies publication. Only the deployment and witness are supplied here.
  (with [route (patch.object project_agent "strategy_route" :wraps project_agent.strategy-route)
         _ (patch.object project_agent "milestone_bindings" :side-effect bindings)
         _baseline (patch.object project_agent baseline-name :side-effect baseline)]
    (setv route.get.return-value resolve)
    (try
      (run-repair case False False)
      (except [error [SyntaxError TypeError ValueError]]
        (.fail case (+ "The checked strategy did not complete its help call: " (str error))))))
  (setv expected [["before" "revision-a"] ["switch" "revision-b"]
                  ["interface" "revision-b"] ["grants" "revision-b"]])
  (when query-self (.append expected ["self" "revision-b"]))
  (.assertEqual case events expected)
  (.assertEqual case resolutions ["revision-a"] "The running strategy must not resolve deployment again.")
  (setv names (get observed "grants"))
  (.assertIsInstance case names list)
  (for [name names] (.assertIsInstance case name str))
  (.assertEqual case names (sorted (set names)))
  (.assertIn case "pin-review-alias" names)
  (when query-self
    (setv description (get observed "self"))
    (.assertIsInstance case description dict)
    (.assertEqual case (.get description "revision") revision-a.id)
    (.assertEqual case (.get description "source") source-a)))

(defclass FixturePreflight [unittest.TestCase]
  (defn test_repair_survives_redeployment_and_can_list_grants [self]
    (run-pinned-repair self False)))

(defclass ProjectHelpSelf [unittest.TestCase]
  (defn test_help_describes_the_running_revision_after_redeployment [self]
    (run-pinned-repair self True)))
