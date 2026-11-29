(import hy unittest proc prog_library)
(import contextlib [closing])
(import pathlib [Path])
(import tempfile [TemporaryDirectory])
(import agent_forms [source-of])
(import audit [Journal disposition model-call now timing-profile])
(import mail_store [open-mail read-since send!])
(import project_agent [policy])

(setv private-prompt "private-reproduce-prompt"
      private-reply "private-reproduce-reply"
      private-mail "private-reproduce-mail")

(defclass RunReviewFixture [unittest.TestCase]
  (defn setUp [self]
    (setv folder (TemporaryDirectory))
    (.addCleanup self folder.cleanup)
    (setv self.root (Path folder.name)
          self.actor "project-coder"
          self.reviewer "usage-reviewer"
          self.topic (hy.read "(topic usage-review)")
          self.opening (hy.read "(review-open)")
          self.journal-path (/ self.root "activity.sqlite3")
          self.board-path (/ self.root "mail.sqlite3")
          self.journal (self.open-journal)
          self.board (self.open-board self.board-path))
    (self.seed-board self.board)
    (for [n (range 13)]
      (self.record-call (if (< n 4) "edit" "test") (if (< n 4) "parsed" "rejected")))
    (with [db (closing (.connect self.journal))]
      (.execute db "CREATE TABLE project_checks (id INTEGER PRIMARY KEY, started_at TEXT NOT NULL, stage TEXT NOT NULL, module_count INTEGER, seconds REAL, outcome TEXT)"))
    (self.record-check "baseline-ci" "pass")
    (self.record-check "reproduce" "error"))

  (defn open-journal [self]
    (Journal (fn [policy prompt] {"source" (+ "(quote " private-reply ")") "subscription" True})
             self.journal-path "fixture"))

  (defn open-board [self path]
    (setv board (open-mail path "run-usage-review-fixture"))
    (.addCleanup self board.close)
    board)

  (defn seed-board [self board]
    (with [board]
      (.executemany board "INSERT INTO members(topic,actor) VALUES (?,?)"
        [[(source-of self.topic) self.actor] [(source-of self.topic) self.reviewer]])
      (send! board "open-review" self.actor self.topic self.opening)
      (send! board "private-note" self.reviewer self.actor private-mail)))

  (defn record-call [self stage decision]
    (disposition self.journal (model-call self.journal policy private-prompt self.actor stage) decision))

  (defn record-check [self stage outcome]
    (with [db (closing (.connect self.journal))]
      (.execute db "INSERT INTO project_checks(started_at,stage,module_count,seconds,outcome) VALUES (?,?,?,?,?)"
        [(now) stage 1 0.01 outcome])))

  (defn notices [self board]
    (get (read-since board self.actor self.topic 0) 0))

  (defn bodies [self board]
    (lfor notice (self.notices board) (get (hy.read notice) -1)))

  (defn run-review [self caps]
    (try
      (setv state (proc.observe (proc.launch (prog_library.library "usage-review" caps) [])))
      (except [error Exception]
        (.fail self (+ "Could not run the checked usage review: " (str error)))))
    (.assertEqual self (get state "status") "done" (str state)))

  (defn legacy-caps [self]
    (prog_library.usage-review-bindings self.journal self.board self.actor self.reviewer self.topic)))

(defclass FixturePreflight [RunReviewFixture]
  (defn test_audit_rows_and_checked_review_contract [self]
    (self.record-check "reproduce" "error")
    (setv profile (timing-profile self.journal-path)
          receipts ((get (self.legacy-caps) "usage-receipts") "edit" "returned" "rejected"))
    (.assertEqual self (len (get profile "calls")) 13)
    (.assertEqual self (len receipts) 0)
    (.assertEqual self
      (lfor row (get profile "checks") [(get row "stage") (get row "outcome")])
      [["baseline-ci" "pass"] ["reproduce" "error"] ["reproduce" "error"]])
    (self.run-review (self.legacy-caps))
    (.assertEqual self (self.bodies self.board) [self.opening])))

(defclass RunUsageReviewTest [RunReviewFixture]
  (defn test_repeated_reproduce_errors_have_one_run_scoped_finding [self]
    (setv bind (getattr prog_library (hy.mangle "usage-review-run-bindings") None))
    (.assertTrue self (callable bind)
      "Expose usage-review-run-bindings(journal, board, reviewer, topic, grant), with a trusted host grant of (resolved journal path, reviewer, topic source).")
    (setv route (source-of self.topic)
          grant #(self.journal.path self.reviewer route))
    (defn review [board]
      (try
        (setv caps (bind self.journal board self.reviewer self.topic grant))
        (except [error Exception]
          (.fail self (+ "An authorized run could not be bound: " (str error)))))
      (self.run-review caps))
    (review self.board)
    (.assertEqual self (self.bodies self.board) [self.opening] "One reproduce error is below threshold.")
    (self.record-check "reproduce" "error")
    ;; Topic membership alone must not mint capabilities to read or post run evidence.
    (for [denied [None #((/ self.root "another-run.sqlite3") self.reviewer route)]]
      (with [(self.assertRaises #(ValueError PermissionError))]
        (bind self.journal self.board self.reviewer self.topic denied)))
    (.assertEqual self (self.bodies self.board) [self.opening])

    (review self.board)
    (setv bodies (self.bodies self.board))
    (.assertEqual self (len bodies) 2 "Two reproduce errors and zero rejected edits should yield one finding.")
    (setv finding (get bodies 1))
    (.assertIsInstance self finding hy.models.Expression)
    (.assertEqual self (len finding) 4)
    (.assertEqual self (list (cut finding 0 3)) (list (hy.read "(usage-finding reproduce-error 2)")))
    (setv ref (get finding 3))
    (.assertIsInstance self ref str)
    (.assertRegex self ref "^[A-Za-z0-9][A-Za-z0-9._:=-]{7,}$")

    (.close self.board)
    (setv self.journal (self.open-journal) self.board (self.open-board self.board-path))
    (review self.board)
    (.assertEqual self (self.bodies self.board) bodies "Reopening and replaying must not append a finding.")
    (setv fresh (self.open-board (/ self.root "fresh-board.sqlite3")))
    (self.seed-board fresh)
    (review fresh)
    (.assertEqual self (self.bodies fresh) bodies "The same evidence must produce the same reference even without a prior finding.")

    (self.record-call "edit" "rejected")
    (self.record-call "edit" "rejected")
    (self.run-review (self.legacy-caps))
    (.assertEqual self (self.bodies self.board) [self.opening finding (hy.read "(usage-finding 2)")])
    (setv transcript (.join "\n" (self.notices self.board)))
    (for [private [private-prompt private-reply private-mail (str self.journal-path)]]
      (.assertNotIn self private transcript))))
