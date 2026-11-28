(import unittest)
(import pathlib [Path])
(import types [SimpleNamespace])
(import tempfile [TemporaryDirectory])
(import unittest.mock [patch])
(import git_publish [git])
(import project_agent [experiment strategy-route])
(import project_fixture [replay])

(defclass ProjectStrategy [unittest.TestCase]
  (defn test-activation-cannot-forge-a-revision-or-remove-mandatory-review [self]
    (with [scratch (TemporaryDirectory)]
      (setv root (/ (Path scratch) "repo"))
      (.mkdir root)
      (git root "init" "-q")
      (.write-text (/ root "GUIDELINES.md") "Require a review.")
      (.write-text (/ root "value.hy") "(setv value 0)")
      (.write-text (/ root "test_base.hy") "(import unittest)")
      (git root "add" ".")
      (git root "-c" "user.name=Test" "-c" "user.email=test@example.test" "commit" "-qm" "Seed")
      (setv invoke (replay '(milestone "Return one." ["value.hy"] "Done.")
                   '(acceptance "test_one.hy" "(import unittest)")
                   '(edits (replace "value.hy" "value 0" "value 1")) '(review "Looks good." 8)))
      (defn check [tree modules]
        (setv ok (or (!= modules ["test_one"]) (= (.read-text (/ tree "value.hy")) "(setv value 1)")))
        {"passed" ok "failed" (not ok) "tests" 1 "log" "Fixture"})
      (for [[tag body reason] [["forge" "\"unverified\"" "host-issued patch"]
                                ["skip" "(baseline! files) (select!) (prove-gap!) (verified-patch!)"
                                 "required GUIDELINES.md review"]]]
        (setv program (SimpleNamespace :id tag :source (+ "(defprog develop [files] " body ")"))
              token (.set strategy-route (fn [] program)))
        (try
          (with [_ (patch "project_agent.check_project" :side_effect check)]
            (setv result (experiment root "HEAD" ["GUIDELINES.md"] "Return one." invoke (/ (Path scratch) tag) :branch tag)))
          (finally (.reset strategy-route token)))
        (.assertEqual self (get result "status") "failed")
        (.assertIn self reason (get result "error"))
        (.assertEqual self (git root "branch" "--list" tag) ""))))

  (defn test-reopened-route-follows-activation-and-retains-a-pin [self]
    (import releases [open-store])
    (import prog_store [Space])
    (import prog_eval [read-prog])
    (import project_agent [deployed-strategy])
    (with [scratch (TemporaryDirectory)]
      (setv path (/ (Path scratch) "programs.sqlite3") route (deployed-strategy path "qa"))
      (with [(.assertRaises self ValueError)] (route))
      (.assertFalse self (.exists path))
      (setv db (open-store (str path)) space (Space db {})
            old (.commit space (read-prog "(defprog develop [files] 1)"))
            new (.edit space old [3] '1 '2))
      (try
        (with [(.assertRaises self ValueError)] (route))
        (.authorize space "qa" "develop" "route-test" (fn [p] (in (p []) [1 2])))
        (.activate space "qa" old None)
        (setv pinned (route))
        (.activate space "qa" new old.id)
        (.assertEqual self pinned.id old.id)
        (.assertEqual self (. (route) id) new.id)
        (finally (.close db))))))
