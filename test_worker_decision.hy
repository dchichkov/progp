(import os unittest)
(import tempfile [TemporaryDirectory])
(import unittest.mock [patch])
(import agent_forms [compile-agent read-agent])
(import identity [principal send-private! private-mail])
(import programs [clamp-goal repository])

(defclass WorkerDecision [unittest.TestCase]
  (defn test-worker-reacts-to-a-resolution-only [self]
    (with [tmp (TemporaryDirectory) _ (patch.dict os.environ {"XDG_STATE_HOME" tmp})]
      (setv repo (repository None clamp-goal) lead (principal "lead@progp.test")
            worker (principal "worker@progp.test")
            source "(defagent worker [repo goal] (if (empty? (mail '(resolved _))) (send! \"lead@progp.test\" '(waiting)) (send! \"lead@progp.test\" '(resumed))) repo)")
      (try (setv run (compile-agent (read-agent source) worker.address))
           (except [e ValueError] (.fail self (str e))))
      (send-private! lead worker.address '(note "Unrelated"))
      (run repo clamp-goal)
      (.assertEqual self (get (private-mail lead) -1 -1) '(waiting))
      (send-private! lead worker.address '(resolved "Use the fixture"))
      (run repo clamp-goal)
      (.assertEqual self (get (private-mail lead) -1 -1) '(resumed)))))
