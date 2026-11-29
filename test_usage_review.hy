(import hy unittest prog_library proc)
(import pathlib [Path])
(import tempfile [TemporaryDirectory])
(import agent_forms [source-of])
(import audit [Journal model-call disposition recent-project-activity])
(import mail_store [open-mail read-since send!])
(import project_agent [policy])

(setv private-input "private-usage-review-input"
      private-source "(quote private-usage-review-reply)")

(defclass ReviewFixture [unittest.TestCase]
  (defn setUp [self]
    (setv folder (TemporaryDirectory))
    (.addCleanup self folder.cleanup)
    (setv root (Path folder.name)
          self.actor "project-coder"
          self.other "project-reviewer"
          self.reviewer "usage-reviewer"
          self.topic (hy.read "(topic usage-review)")
          self.journal (Journal (fn [policy prompt] {"source" private-source "subscription" True})
                                (/ root "activity.sqlite3") "fixture")
          self.board (open-mail (/ root "mail.sqlite3") "usage-review-fixture")
          self.opening (hy.read "(review-open)"))
    (.addCleanup self self.board.close)
    (with [self.board]
      (.executemany self.board "INSERT INTO members(topic,actor) VALUES (?,?)"
                    [[(source-of self.topic) self.actor] [(source-of self.topic) self.reviewer]])
      (send! self.board "open-review" self.actor self.topic self.opening))
    (setv self.first (self.record self.actor "edit" "rejected"))
    (self.record self.other "edit" "rejected")
    (self.record self.actor "edit" "parsed")
    (self.record self.actor "test" "rejected"))

  (defn record [self actor stage decision]
    (setv reply (model-call self.journal policy private-input actor stage))
    (disposition self.journal reply decision)
    reply)

  (defn notices [self]
    (get (read-since self.board self.actor self.topic 0) 0))

  (defn bodies [self]
    (lfor notice (self.notices) (get (hy.read notice) -1))))

(defclass FixturePreflight [ReviewFixture]
  (defn test_real_receipts_and_authorized_topic [self]
    (setv receipts (recent-project-activity self.journal self.actor))
    (.assertEqual self (get self.first "source") private-source)
    (.assertEqual self (get receipts 0 "id") (get self.first "activity_id"))
    (.assertEqual self
      (lfor row receipts [(get row "stage") (get row "status") (get row "decision")])
      [["edit" "returned" "rejected"] ["edit" "returned" "parsed"] ["test" "returned" "rejected"]])
    (.assertEqual self (lfor row (recent-project-activity self.journal self.other) (get row "decision")) ["rejected"])
    (.assertEqual self (self.bodies) [self.opening])))

(defclass UsageReviewTest [ReviewFixture]
  (defn test_checked_review_posts_only_a_new_scoped_count [self]
    (setv bindings (getattr prog_library (hy.mangle "usage-review-bindings") None))
    (.assertTrue self (callable bindings) "Expose scoped usage-review-bindings for the checked policy.")
    (defn review []
      (setv caps (bindings self.journal self.board self.actor self.reviewer self.topic))
      (try
        (setv program (prog_library.library "usage-review" caps))
        (except [error ValueError]
          (.fail self (+ "The checked usage-review policy could not be loaded: " (str error)))))
      (setv state (proc.observe (proc.launch program [])))
      (.assertEqual self (get state "status") "done" (str state)))
    (review)
    (.assertEqual self (self.bodies) [self.opening] "Only one rejected edit belongs to the reviewed actor.")
    (self.record self.actor "edit" "rejected")
    (review)
    (setv expected [self.opening (hy.read "(usage-finding 2)")])
    (.assertEqual self (self.bodies) expected)
    (review)
    (.assertEqual self (self.bodies) expected "Unchanged evidence must not append another finding.")
    (setv transcript (.join "\n" (self.notices)))
    (.assertNotIn self private-input transcript)
    (.assertNotIn self "private-usage-review-reply" transcript)))
