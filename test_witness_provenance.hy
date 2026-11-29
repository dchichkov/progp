(import hashlib json subprocess unittest)
(import pathlib [Path])
(import tempfile [TemporaryDirectory])
(import git_publish [git])
(import project_witness [load-witness])

(defclass WitnessProvenance [unittest.TestCase]
  (defn setUp [self]
    (setv scratch (TemporaryDirectory) root (Path scratch.name)
          self.repo (/ root "repo") self.report-path (/ root "report.json")
          self.patch-path (/ root "change.patch")
          self.test-name "test_witness_subject.hy"
          self.test-path (/ self.repo self.test-name)
          self.subject-path (/ self.repo "subject.hy")
          self.binary-path (/ self.repo "payload.bin"))
    (.addCleanup self scratch.cleanup)
    (.mkdir self.repo)
    (git self.repo "init" "-q")
    (git self.repo "config" "user.name" "Witness Test")
    (git self.repo "config" "user.email" "witness@example.test")
    (git self.repo "config" "commit.gpgsign" "false")
    (git self.repo "config" "core.autocrlf" "false")
    (.write-bytes self.subject-path b"(setv answer 0)\n")
    (.write-bytes self.binary-path b"\x00base\n")
    (git self.repo "add" "--" "subject.hy" "payload.bin")
    (git self.repo "commit" "-qm" "Base")
    (setv self.base (git self.repo "rev-parse" "HEAD")
          self.other-base (git self.repo "commit-tree"
            (git self.repo "rev-parse" "HEAD^{tree}") "-p" self.base "-m" "Different base")
          self.source (.encode #[source[(import unittest)
(import subject [answer])

(defclass SubjectTest [unittest.TestCase]
  (defn test-answer [self]
    ;; Café: preserve the UTF-8 bytes and final newline.
    (.assertEqual self answer 1)))
]source] "utf-8"))
    (.write-bytes self.subject-path b"(setv answer 1)\n")
    (.write-bytes self.binary-path (bytes (range 256)))
    (.write-bytes self.test-path self.source)
    (git self.repo "add" "--" "subject.hy" "payload.bin" self.test-name)
    (git self.repo "commit" "-qm" "Fix with acceptance test")
    (setv self.commit (git self.repo "rev-parse" "HEAD")
          patch-bytes (.commit-patch self)
          self.green {"acceptance" {"tests" 1 "passed" True}
                      "regressions" {"tests" 1 "passed" True}}
          self.report {"goal" "Make the answer one." "base" self.base "commit" self.commit
                       "test" self.test-name "status" "passed"
                       "patch_sha256" (.hexdigest (hashlib.sha256 patch-bytes))
                       "red" {"tests" 1 "failed" True "passed" False}
                       "baseline" {"tests" 1 "passed" True}
                       "attempts" [self.green]})
    (.assertIn self b"GIT binary patch" patch-bytes)
    (.write-bytes self.patch-path patch-bytes))

  (defn commit-patch [self #* paths]
    (subprocess.check-output ["git" "-C" (str self.repo) "diff" "--binary"
                              "--no-ext-diff" "--no-textconv" "--no-renames"
                              self.base self.commit "--" #* paths]))

  (defn load-report [self [changes None]]
    (setv report (.copy self.report))
    (when changes (.update report changes))
    (.write-text self.report-path (json.dumps report) :encoding "utf-8")
    (load-witness self.repo self.report-path))

  (defn test-pinned-source-does-not-touch-index-or-worktree [self]
    (.write-bytes self.test-path b"; staged version\n")
    (git self.repo "add" "--" self.test-name)
    (.write-bytes self.test-path b"; unstaged version\n")
    (setv index (/ self.repo ".git" "index")
          paths [self.test-path self.subject-path self.binary-path]
          before-index (.read-bytes index)
          before-files (lfor path paths (.read-bytes path))
          witness (.load-report self))
    (.assertEqual self witness.source (.decode self.source "utf-8"))
    (.assertEqual self (.read-bytes index) before-index)
    (.assertEqual self (lfor path paths (.read-bytes path)) before-files)
    (.assertEqual self (git self.repo "rev-parse" "HEAD") self.commit))

  (defn test-rejects-bad-digest [self]
    (with [(.assertRaises self ValueError)]
      (.load-report self {"patch_sha256" (* "0" 64)})))

  (defn test-rejects-patch-with-correct-digest-but-wrong-tree [self]
    (setv partial (.commit-patch self "subject.hy" "payload.bin"))
    (.write-bytes self.patch-path partial)
    (with [(.assertRaises self #(ValueError subprocess.CalledProcessError))]
      (.load-report self {"patch_sha256" (.hexdigest (hashlib.sha256 partial))})))

  (defn test-rejects-mismatched-base-even-with-identical-base-tree [self]
    (with [(.assertRaises self ValueError)]
      (.load-report self {"base" self.other-base})))

  (defn test-rejects-nonred-or-error-ci [self]
    (for [red [{"tests" 1 "failed" False "passed" True}
               {"tests" 1 "failed" False "passed" False "error" "runner error"}]]
      (with [_ (.subTest self :red red) _ (.assertRaises self ValueError)]
        (.load-report self {"red" red}))))

  (defn test-rejects-absent-new-test [self]
    (with [(.assertRaises self ValueError)]
      (.load-report self {"test" "test_missing_witness.hy"})))

  (defn test-rejects-failed-final-attempt-even-after-green [self]
    (for [gate ["acceptance" "regressions"]]
      (setv final (.copy self.green)
            (get final gate) {"tests" 1 "passed" False "failed" True})
      (with [_ (.subTest self :gate gate) _ (.assertRaises self ValueError)]
        (.load-report self {"attempts" [self.green final]})))))
