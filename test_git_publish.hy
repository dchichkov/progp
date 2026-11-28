(import json os unittest)
(import unittest.mock [patch])
(import pathlib [Path])
(import tempfile [TemporaryDirectory])
(import agent_forms [commit-agent!])
(import releases [open-store])
(import git_publish [experiment-base git publish!])

(setv original "(defagent coder [repo goal] (until (satisfies? repo goal) (revise! repo goal (diagnose repo))) repo)"
      improved (.replace original "(diagnose repo)" "(first-failure repo)"))

(defclass Publication [unittest.TestCase]
  (defn setUp [self]
    (setv folder (TemporaryDirectory) state (TemporaryDirectory) self.root (Path folder.name))
    (.addCleanup self state.cleanup)
    (.addCleanup self folder.cleanup)
    (setv env (patch.dict os.environ {"XDG_STATE_HOME" state.name}))
    (.start env)
    (.addCleanup self env.stop)
    (git self.root "init" "-b" "main")
    (git self.root "config" "user.name" "Test")
    (git self.root "config" "user.email" "test@example.invalid")
    (.write-text (/ self.root "coder.arti") (+ original "\n"))
    (git self.root "add" "coder.arti")
    (git self.root "commit" "-m" "Baseline")
    (setv self.base (experiment-base self.root)
          self.store (open-store ":memory:")
          incumbent (commit-agent! self.store original)
          winner (commit-agent! self.store improved incumbent)
          self.report {"git_base" self.base "incumbent" incumbent "winner" winner
                       "forks" [{"source" improved "revision" winner}]
                       "confirmation" [{"revision" winner "calls" 2 "solved" 2 "trials" [{} {}] "usd" 0.0}]})
    (.addCleanup self self.store.close)
    (.execute self.store "CREATE TABLE researcher_runs(id INTEGER PRIMARY KEY,report TEXT)"))

  (defn save [self]
    (.execute self.store "INSERT OR REPLACE INTO researcher_runs VALUES(1,?)" [(json.dumps self.report)]))

  (defn test-publish-from-recorded-base [self]
    (self.save)
    (git self.root "commit" "--allow-empty" "-m" "Later main")
    (.write-text (/ self.root "new.txt") "staged")
    (git self.root "add" "new.txt")
    (.write-text (/ self.root "coder.arti") "local edits")
    (setv before (git self.root "status" "--porcelain")
          [branch commit] (publish! self.store self.root 1))
    (.assertEqual self before (git self.root "status" "--porcelain"))
    (.assertEqual self "main" (git self.root "branch" "--show-current"))
    (.assertIsNone self (experiment-base self.root))
    (.assertEqual self self.base (git self.root "rev-parse" (+ commit "^")))
    (.assertEqual self "coder.arti" (git self.root "diff" "--name-only" self.base commit))
    (.assertEqual self improved (git self.root "show" (+ commit ":coder.arti")))
    (.assertEqual self [branch commit] (publish! self.store self.root 1))
    (git self.root "branch" "-f" branch "main")
    (with [(.assertRaisesRegex self ValueError "different history")] (publish! self.store self.root 1))
    (.assertEqual self (git self.root "rev-parse" "main") (git self.root "rev-parse" branch)))

  (defn test-legacy-and-mismatch [self]
    (.pop self.report "git_base")
    (self.save)
    (with [(.assertRaisesRegex self ValueError "legacy-base")] (publish! self.store self.root 1))
    (.write-text (/ self.root "coder.arti") improved)
    (git self.root "commit" "-am" "Different coder")
    (with [(.assertRaisesRegex self ValueError "differs")] (publish! self.store self.root 1 "HEAD"))
    (setv [branch commit] (publish! self.store self.root 1 self.base))
    (.assertIn self "Base-Origin: reconstructed" (git self.root "show" "-s" "--format=%B" commit)))

  (defn test-dirty-run-cannot-be-rebound [self]
    (setv (get self.report "git_base") None)
    (self.save)
    (with [(.assertRaisesRegex self ValueError "No clean Git base")] (publish! self.store self.root 1))
    (with [(.assertRaisesRegex self ValueError "cannot be overridden")] (publish! self.store self.root 1 self.base))))

(when (= __name__ "__main__") (unittest.main))
