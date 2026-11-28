(import hy os unittest)
(import tempfile [TemporaryDirectory])
(import unittest.mock [patch])
(import agent_forms [compile-agent read-agent])
(import identity)
(import programs [repository clamp-goal])

(defclass AgentPrivateBlockerTriageTest [unittest.TestCase]
  (defn test_supervisor_resolves_private_blocker [self]
    (setv open-issues (getattr identity (hy.mangle "open-issues") None))
    (.assertTrue self (callable open-issues) "identity.open-issues must exist")
    (with [state (TemporaryDirectory)
           _ (patch.dict os.environ {"XDG_STATE_HOME" state})]
      (setv supervisor (identity.principal)
            worker (identity.principal)
            source "(defagent supervisor [repo goal] (let [ticket (first (issues))] (resolve! (nth 1 ticket) \"Use fixture\")) repo)")
      (identity.send-private! worker supervisor.address '(blocked "Review mail" "Need fixture"))
      (.assertEqual self (len (open-issues supervisor)) 1)
      (try
        (setv agent (compile-agent (read-agent source) :address supervisor.address))
        (except [err ValueError]
          (.fail self (+ "Checked agents must accept (issues) and (resolve! id decision): " (str err)))))
      (.assertTrue self (callable agent))
      (agent (repository None clamp-goal) clamp-goal)
      (setv inbox (identity.private-mail worker))
      (.assertEqual self (len inbox) 1)
      (.assertEqual self (get inbox 0 -1) '(resolved "Use fixture"))
      (.assertEqual self (str (get inbox 0 3)) supervisor.address)
      (.assertEqual self (open-issues supervisor) []))))
