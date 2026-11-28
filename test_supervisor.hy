(import os unittest)
(import tempfile [TemporaryDirectory])
(import unittest.mock [patch])
(import agent_forms [compile-agent read-agent])
(import identity [fresh-address principal private-mail])
(import plan_submission [read-plan])
(import programs [repository clamp-goal])

(defclass SupervisorTests [unittest.TestCase]
  (defn checked [self source role]
    (try
      (compile-agent (read-agent source) (fresh-address role))
      (except [err ValueError]
        (.fail self f"Expected checked agent syntax to compile: {err}"))))

  (defn test_worker_sends_to_immediate_checked_caller [self]
    (with [state (TemporaryDirectory)
           _ (patch.dict os.environ {"XDG_STATE_HOME" state})]
      (setv repo (repository None clamp-goal)
            source "(defagent worker [repo goal] (send! (supervisor) '(blocked \"Review mail\" \"Need a decision\")) repo)"
            boss (self.checked "(defagent boss [repo worker goal] (worker repo goal) repo)" "boss")
            worker (self.checked source "worker"))
      (.assertNotEqual self boss.address worker.address)
      (.assertIs self (boss repo worker clamp-goal) repo)
      (setv inbox (private-mail (principal boss.address)))
      (.assertEqual self (len inbox) 1)
      (.assertEqual self (get inbox 0 -1) '(blocked "Review mail" "Need a decision"))
      (.assertEqual self (str (get inbox 0 3)) worker.address)
      (try
        (read-plan (+ "(run-plan " source " (goal \"Review mail\" \"test_supervisor\"))"))
        (except [err ValueError]
          (.fail self f"Expected a plan to accept the supervisor send target: {err}")))))

  (defn test_outermost_supervisor_is_none_before_and_after_nested_failure [self]
    (with [state (TemporaryDirectory)
           _ (patch.dict os.environ {"XDG_STATE_HOME" state})]
      (setv repo (repository None clamp-goal)
            probe (self.checked "(defagent probe [repo worker goal] (worker repo (supervisor) goal) repo)" "probe")
            observer (self.checked "(defagent observer [repo worker goal] repo)" "observer")
            boss (self.checked "(defagent boss [repo worker goal] (worker repo goal) repo)" "boss")
            failing (self.checked "(defagent failing [repo goal] (goal repo goal) repo)" "failing")
            observed []
            run-observer observer.run)
      ;; Record the checked argument at the host boundary, then run the real observer.
      (setv observer.run (fn [repo worker goal]
                            (.append observed worker)
                            (run-observer repo worker goal)))
      (.assertIs self (probe repo observer clamp-goal) repo)
      (with [(.assertRaisesRegex self ValueError "must be an Articoder agent")]
        (boss repo failing clamp-goal))
      (.assertIs self (probe repo observer clamp-goal) repo)
      (.assertEqual self observed [None None]))))
