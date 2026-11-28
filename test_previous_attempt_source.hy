(import unittest)

(defclass PreviousAttemptEvidence [unittest.TestCase]
  (defn test-malformed-proposal-is-opt-in-retry-evidence [self]
    (import agent_forms [compile-agent compile-evidence read-agent])
    (import programs [repository clamp-goal read-revision])
    (setv rejected "  (max lower\n    value  "
          repaired "(min upper (max lower value))"
          diagnostic (get (read-revision rejected (get clamp-goal :params)) :error)
          current-line "Current Hy expression: (max lower value)\n")
    (for [opt-in [True False]]
      (with [(self.subTest :opt_in opt-in)]
        (setv prompts [] replies (iter [rejected repaired]))
        (defn propose [prompt]
          (.append prompts prompt)
          (next replies))
        (setv repo (repository propose clamp-goal)
              previous (compile-evidence '(previous-attempt-source repo))
              evidence (if opt-in "(context (diagnose repo) (previous-attempt-source repo))" "(diagnose repo)")
              coder (compile-agent (read-agent f"(defagent coder [repo goal] (until (satisfies? repo goal) (revise! repo goal {evidence}) (test! repo)) repo)")))
        (.assertEqual self (previous repo clamp-goal) "")
        (.assertIs self (coder repo clamp-goal) repo)
        (.assertEqual self (len prompts) 2)
        (setv [first-prompt retry-prompt] prompts)
        (.assertIn self current-line first-prompt)
        (.assertIn self "clamp(9, 0, 5)" first-prompt)
        (.assertNotIn self rejected first-prompt)
        (.assertIn self current-line retry-prompt)
        (.assertIn self diagnostic retry-prompt)
        (.assertEqual self (in rejected retry-prompt) opt-in)
        (.assertEqual self (get repo :failures) [])
        (.assertEqual self (get repo :history -1 :source) repaired)))))
