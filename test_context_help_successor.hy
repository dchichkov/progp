(import hy json re unittest)
(import types [SimpleNamespace])
(import unittest.mock [patch])
(import project_agent)
(import project_fixture [check-fixture])
(import test_project_operation_grants [run-repair])

(defclass RecordedTurn []
  (defn __init__ [self upstream]
    (setv self.upstream upstream self.prompts [] self.reply None))
  (defn __getattr__ [self name]
    (getattr self.upstream name))
  (defn __call__ [self #* args #** kwargs]
    (.append self.prompts (repr [args kwargs]))
    ;; Keep the fixture's stage reply without consuming the next stage's reply.
    (when (= (len self.prompts) 1)
      (setv self.reply (self.upstream #* args #** kwargs)))
    self.reply))

(defn revision [ident marker]
  (SimpleNamespace :id ident :source (+
    "(defprog develop [files] (baseline! files) (select!) "
    "(review! (do (prove-gap!) (verified-patch!)))) ;; " marker "\n")))

(defn assert-label [case prompt label ident]
  (.assertRegex case prompt (+ "(?is)\\b" label "(?:\\b|_)(?:(?!\\b"
    (if (= label "running") "successor" "running")
    "(?:\\b|_)).){0,400}" (re.escape ident))))

(defn run-turn [case active successor visible? query-help?]
  (setv running (get active 0)
        seen False
        baseline-name (hy.mangle "baseline!")
        baseline (getattr project_agent baseline-name)
        ask project_agent.ask
        decode project_agent.read-response)
  ;; Supply only the existing read route: a restricted caller still sees A
  ;; after B is deployed. The real project coder pins and runs the definition.
  (defn resolve []
    (if visible? (get active 0) running))
  (defn redeploy [run files]
    (setv (get active 0) successor)
    (baseline run files))
  (defn record-ask [run stage contract context #** options]
    (nonlocal seen)
    (when (or seen (!= stage "test"))
      (return (ask run stage contract context #** options)))
    (setv seen True)
    (.assertIs case (get active 0) successor)
    (setv upstream (get run :invoke)
          provider (RecordedTurn upstream)
          sources (get context "sources")
          supplied False expected None)
    (.assertTrue case sources "The repair fixture must select real project source.")
    (setv query (if query-help? "(help self)"
      (+ "(context-read \"sources\" " (json.dumps (next (iter sources))) " 1 1)")))
    (defn scripted-reply [reply #* args #** kwargs]
      (nonlocal supplied expected)
      (if supplied
        (decode reply #* args #** kwargs)
        (do
          (when query-help?
            (.assertIn case "(help self)" (get provider.prompts 0)
              "The recorded project turn must offer contextual help."))
          (setv expected (decode reply #* args #** kwargs) supplied True)
          (decode query #* args #** kwargs))))
    (setv (get run :invoke) provider)
    (try
      (with [(patch.object project_agent "read_response" :side-effect scripted-reply)]
        (setv answer (ask run stage contract context #** options)))
      (finally (setv (get run :invoke) upstream)))
    (.assertEqual case (len provider.prompts) 2 "An optional query must return to the same edit agent.")
    (.assertEqual case answer expected "The optional query is not the stage reply.")
    (setv prompt (get provider.prompts 1))
    (if query-help?
      (do
        (assert-label case prompt "running" running.id)
        (.assertIn case (.strip running.source) prompt)
        (when (!= running.id successor.id)
          (if visible?
            (assert-label case prompt "successor" successor.id)
            (do
              (.assertNotIn case successor.id prompt)
              (.assertNotIn case (.strip successor.source) prompt)))))
      (.assertNotEqual case prompt (get provider.prompts 0)))
    answer)
  (with [route (patch.object project_agent "strategy_route" :wraps project_agent.strategy-route)
         _ (patch.object project_agent baseline-name :side-effect redeploy)
         _ (patch.object project_agent "ask" :side-effect record-ask)
         _ (patch "project_agent.check_project" :side-effect check-fixture)]
    (setv route.get.return-value resolve)
    (run-repair case False False))
  (.assertTrue case seen "The repair must reach the recorded acceptance turn."))

(defn exercise [case query-help?]
  (setv a (revision "revision-alpha-583" "alpha checked definition")
        b (revision "revision-beta-719" "beta checked definition")
        active [a])
  (run-turn case active b True query-help?)
  ;; Reuse the deployment for a new project turn, which now pins B.
  (run-turn case active b True query-help?)
  (run-turn case [a] b False query-help?))

(defclass FixturePreflight [unittest.TestCase]
  (defn test_recorded_repair_turns_can_read_pinned_context [self]
    (exercise self False)))

(defclass ContextHelpSuccessor [unittest.TestCase]
  (defn test_help_keeps_the_running_definition_and_only_names_visible_successors [self]
    (exercise self True)))
