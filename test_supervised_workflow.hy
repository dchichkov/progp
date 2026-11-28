(import os unittest)
(import pathlib [Path])
(import tempfile [TemporaryDirectory])
(import unittest.mock [patch])
(import agent_forms [compile-agent read-agent])
(import git_publish [git verify-author])
(import identity [principal private-mail])
(import plan_project [project-goal project-repository])
(import work [observe])

(defclass SupervisedWork [unittest.TestCase]
  (defn test-worker-to-supervisor-to-versioned-followup [self]
    (with [scratch (TemporaryDirectory) _ (patch.dict os.environ {"XDG_STATE_HOME" scratch})]
      (setv root (/ (Path scratch) "repo"))
      (.mkdir root)
      (git root "init" "-q")
      (git root "-c" "user.name=Test" "-c" "user.email=test@example.test"
           "-c" "commit.gpgsign=false" "commit" "-qm" "Base" "--allow-empty")
      (setv parent (project-repository root "HEAD" (/ (Path scratch) "forks") None "fixture")
            child ((get parent :fork) parent)
            goal (project-goal "Review mail" (fn [rev] True))
            worker-address "worker@progp.test" lead-address "lead@progp.test"
            worker (compile-agent (read-agent "(defagent worker [repo goal] (send! (supervisor) '(blocked \"Review mail\" \"Missing fixture\")) repo)") worker-address)
            supervisor-source "(defagent lead [repo worker goal]
              (worker repo goal)
              (let [tickets (issues)]
                (for [ticket tickets]
                  (push (subst (nth 3 ticket) 'title '(item open title)) (todo))
                  (resolve! (nth 1 ticket) \"Use an offline fixture\")))
              repo)"
            lead (try (compile-agent (read-agent supervisor-source) lead-address)
                      (except [err ValueError] (.fail self (str err)))))
      (lead child worker goal)
      (.assertEqual self (observe '(todo) parent) '(todo))
      (.assertEqual self (observe '(todo) child) '(todo (item open "Review mail")))
      (verify-author (get child :snapshot :root) (get child :snapshot :commit) lead-address)
      (setv inbox (private-mail (principal worker-address "fixture"))
            blocker (get (private-mail (principal lead-address "fixture")) -1))
      (.assertEqual self (get inbox -1 -1) '(resolved "Use an offline fixture"))
      (.assertEqual self (get inbox -1 7) (get blocker 1))
      (.assertEqual self (private-mail (principal "bystander@progp.test" "fixture")) []))))
