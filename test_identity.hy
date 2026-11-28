(import os unittest)
(import contextlib [closing])
(import pathlib [Path])
(import tempfile [TemporaryDirectory])
(import unittest.mock [patch])
(import agent_forms [commit-agent! compile-agent load-agent read-agent])
(import git_publish [git publish-branch verify-author])
(import identity [principal private-mail])
(import plan_submission [read-plan])
(import programs [repository clamp-goal])
(import project_fixture [mail-fixture])
(import project_review [review-run])
(import releases [open-store])
(import signing [signer])
(import hashlib json)

(defclass Identities [unittest.TestCase]
  (defn setUp [self]
    (setv temp (TemporaryDirectory) self.root (Path temp.name))
    (.addCleanup self temp.cleanup)
    (setv env (patch.dict os.environ {"XDG_STATE_HOME" (str (/ self.root "state"))}))
    (.start env)
    (.addCleanup self env.stop))

  (defn test-delegates-have-private-mail-and-can-address-the-caller [self]
    (setv parent (principal)
          repo (repository None clamp-goal :actor parent)
          supervisor (compile-agent (read-agent "(defagent boss [repo a b] (send! (identity a) '(task)) (a repo (identity)) (b repo (identity)) repo)"))
          source "(defagent worker [repo boss] (send! (identity) '(note \"scratch\")) (send! boss '(ready)) repo)")
    (with [db (closing (open-store ":memory:"))]
      (setv ident (commit-agent! db source)
            a (load-agent db ident) b (load-agent db ident))
      (supervisor repo a b)
      (.assertNotEqual self a.address b.address)
      (setv inbox (private-mail parent))
      (.assertCountEqual self [a.address b.address] (lfor msg inbox (str (get msg 3))))
      (.assertTrue self (all (gfor msg inbox (= (get msg -1) '(ready)))))
      (for [agent [a b]]
        (setv received (private-mail (principal agent.address)) note (get received -1))
        (.assertEqual self (len received) (if (is agent a) 2 1))
        (when (is agent a) (.assertEqual self (get received 0 -1) '(task)))
        (.assertEqual self (str (get note 3)) agent.address)
        (.assertEqual self (get note -1) '(note "scratch"))))
    ;; Read real mail as evidence in an ordinary repair.
    (setv prompts [] (get repo :propose) (fn [text] (.append prompts text) "(min upper (max lower value))"))
    ((compile-agent (read-agent "(defagent coder [repo goal] (revise! repo goal (mail)) repo)")) repo clamp-goal)
    (.assertIn self "(ready)" (get prompts 0))
    (.assertNotIn self "scratch" (get prompts 0))
    (for [source ["(defagent bad [repo goal] (mail \"peer@progp.test\") repo)"
                  "(defagent bad [repo goal] (identity \"peer@progp.test\") repo)"
                  "(defagent bad [repo goal] (send! goal goal \"pretend\") repo)"]]
      (with [(.assertRaises self ValueError)] (compile-agent (read-agent source))))
    (read-plan "(run-plan (defagent writer [repo goal] (send! (identity) '(note \"private\")) (coder repo goal)) (goal \"Repair it\" \"test_fix\"))")
    None)

  (defn test-signed-author-receives-review-in-a-reopened-mailbox [self]
    (setv root (/ self.root "repo"))
    (.mkdir root)
    (git root "init" "-q")
    (git root "-c" "user.name=Test" "-c" "user.email=test@example.invalid" "commit" "-qm" "Base" "--allow-empty")
    (setv base (git root "rev-parse" "HEAD") author (principal "sam@progp.test" "fixture")
          peer (principal "peer@progp.test" "fixture"))
    (.write-text (/ root "one.hy") "(setv value 1)\n")
    (git root "add" "one.hy")
    (setv tree (git root "write-tree") ref "refs/heads/review"
          commit (publish-branch root ref base tree "Add one" author.address))
    (verify-author root commit author.address)
    (.assertEqual self author.address (git root "show" "-s" "--format=%ae" commit))
    (.assertEqual self commit (publish-branch root ref base tree "Add one" author.address))
    (with [(.assertRaises self ValueError)] (publish-branch root ref base tree "Add one" peer.address))
    ;; Even matching author and committer headers cannot substitute a different key.
    (setv forged (git root #* (signer peer.address True) "-c" "user.name=Sam" "-c" "user.email=sam@progp.test"
                      "commit-tree" "-S" tree "-p" base :data "Different signer"))
    (with [(.assertRaises self ValueError)] (verify-author root forged author.address))
    (setv change (+ (git root "diff" "--binary" base commit) "\n")
          previous (/ self.root "report.json")
          report {"identity" author.address "base" base "commit" commit "status" "passed"
                  "patch_sha256" (.hexdigest (hashlib.sha256 (.encode change)))
                  "milestone" {"claim" "Add one"} "documents" []
                  "attempts" [{"acceptance" {"tests" 1} "regressions" {"tests" 1}}]})
    (.write-text previous (json.dumps report))
    (.write-text (/ self.root "change.patch") change)
    (with [(patch (+ "project_review." (hy.mangle "send-private!")) :side_effect (RuntimeError "delivery interrupted"))]
      (with [(.assertRaisesRegex self RuntimeError "delivery interrupted")]
        (review-run root previous (/ self.root "review") "fixture" mail-fixture)))
    (review-run root previous (/ self.root "review") "fixture" mail-fixture)
    (review-run root previous (/ self.root "resume") "fixture" (fn [#* _] (.fail self "Duplicate review")))
    (setv [reply] (private-mail (principal author.address "fixture")))
    (.assertEqual self (str (get reply 3)) "reviewer@progp.test")
    (.assertEqual self (get reply -1 0) 'review-of)
    (.assertEqual self (get reply -1 -1 0) 'review)
    (.assertEqual self [] (private-mail peer))
    (.assertEqual self [] (private-mail (principal author.address "subscription")))))
