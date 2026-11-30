(import hy sqlite3 subprocess threading unittest re)
(import concurrent.futures [ThreadPoolExecutor])
(import contextlib [closing])
(import proc prog_library review_board :as rb)
(import agent_forms [source-of])
(import mail_store [open-mail subscribe! send! read-since])
(import test_run_usage_review [RunReviewFixture private-prompt private-reply private-mail])

(defclass ThreadFixture [RunReviewFixture]
  (defn setUp [self]
    (RunReviewFixture.setUp self)
    (subprocess.run ["git" "init" "-q" (str self.root)] :check True)
    (setv self.backend "fixture" self.reader rb.desktop-reader self.public rb.board
          self.path (rb.board-file self.root self.backend)
          self.db (open-mail self.path (rb.board-identity self.backend))
          self.other (hy.read "(topic separate-review)"))
    (.addCleanup self self.db.close)
    (with [self.db]
      (for [topic [self.public self.other] actor [self.reader self.reviewer]]
        (.execute self.db "INSERT OR IGNORE INTO members(topic,actor) VALUES (?,?)" [(source-of topic) actor]))
      (subscribe! self.db self.reader self.public '_)
      (send! self.db "private" self.reviewer self.reader private-mail)
      (setv self.private-id (self.last-id))
      (send! self.db "elsewhere" self.reviewer self.other '(other-opening))
      (setv self.other-id (self.last-id))
      (send! self.db "old" self.reviewer self.public '(review-opening))
      (setv self.old (self.last-id)))
    (setv ctx (rb.board-reply-context self.root self.backend self.reviewer self.old))
    (.assertIsNotNone self ctx)
    ((get ctx 1) "newer" '(newer-public-post) self.old)
    (setv self.newer (self.last-id))
    (self.record-check "reproduce" "error"))

  (defn last-id [self]
    (get (.fetchone (.execute self.db "SELECT max(id) FROM messages")) 0))

  (defn grant [self topic #* suffix]
    (+ #(self.journal.path self.reviewer (source-of topic)) suffix))

  (defn execute-review [self topic grant [gate None] [seen None]]
    ;; Connections are created and closed on the worker that uses them.
    (setv bind (getattr prog_library (hy.mangle "usage-review-run-bindings") None))
    (.assertTrue self (callable bind) "Missing run review binding")
    (with [db (closing (sqlite3.connect self.path :timeout 10))]
      (.execute db "PRAGMA foreign_keys=ON")
      (setv caps (bind (self.open-journal) db self.reviewer topic grant))
      (when (is-not gate None)
        (.assertIn self "prior-review-finding" caps)
        (setv lookup (get caps "prior-review-finding"))
        (defn synchronized-lookup [rows count]
          (setv prior (lookup rows count))
          (.append seen prior)
          (.wait gate :timeout 10)
          prior)
        (setv (get caps "prior-review-finding") synchronized-lookup))
      (proc.observe (proc.launch (prog_library.library "usage-review" caps) []))))

  (defn successful [self topic grant [gate None] [seen None]]
    (try
      (setv state (self.execute-review topic grant gate seen))
      (except [e Exception] (.fail self (+ "Authorized checked review did not finish: " (repr e)))))
    (.assertEqual self (get state "status") "done" (str state)))

  (defn paired [self grant]
    (setv gate (threading.Barrier 2) seen [])
    (with [pool (ThreadPoolExecutor :max-workers 2)]
      (setv jobs (lfor i (range 2) (.submit pool self.successful self.public grant gate seen)))
      (for [job jobs] (.result job)))
    seen)

  (defn page [self after]
    (rb.board-page self.root self.backend self.reader self.public :after after))

  (defn inbox [self topic after]
    (get (read-since self.db self.reader topic after) 0))

  (defn check-finding [self notices count]
    (.assertEqual self (len notices) 1 "A subscriber must see one new notice")
    (setv body (get (hy.read (get notices 0)) -1))
    (.assertIsInstance self body hy.models.Expression)
    (.assertEqual self (list (cut body 0 3)) [(hy.models.Symbol "usage-finding") (hy.models.Symbol "reproduce-error") (hy.models.Integer count)])
    (.assertEqual self (len body) 4)
    (.assertIsInstance self (get body 3) str)
    (.assertRegex self (get body 3) "^[A-Za-z0-9][A-Za-z0-9._:=-]{7,}$")
    (get body 3))

  (defn assert-thread [self child parent]
    (setv ctx (rb.board-reply-context self.root self.backend self.reader child))
    (.assertIsNotNone self ctx)
    (setv post (get ctx 0) notices (get (self.page (- child 1)) 2))
    (.assertEqual self (list (cut notices 1 None)) [post])
    (.assertEqual self (get post 1) (hy.models.Integer child))
    (.assertEqual self (list (cut post 6 8)) [(hy.models.Keyword "in-reply-to") (hy.models.Integer parent)])
    (.assertEqual self (.fetchall (.execute self.db "SELECT message FROM inbox WHERE actor=? AND message=?" [self.reader child])) [#(child)])))

(defclass FixturePreflight [ThreadFixture]
  (defn test_existing_board_writer_reader_and_two_checked_workers [self]
    (.assertIn self "newer-public-post" (str (self.page self.old)))
    (self.assert-thread self.newer self.old)
    (setv legacy (self.grant self.public))
    (self.successful self.public legacy)
    (self.check-finding (self.inbox self.public self.newer) 2)
    ;; Both workers really enter the checked lookup, on already published evidence.
    (setv seen (self.paired legacy))
    (.assertEqual self (len seen) 2)
    (.assertNotIn self None seen)
    (self.check-finding (self.inbox self.public self.newer) 2)))

(defclass ThreadedReviewTest [ThreadFixture]
  (defn test_racing_checked_reviews_and_durable_replay [self]
    (setv grant (self.grant self.public self.old))
    ;; A stable reply must be right at insertion, not repaired by UPDATE.
    (with [self.db]
      (.execute self.db "CREATE TRIGGER immutable_posts BEFORE UPDATE ON messages BEGIN SELECT RAISE(ABORT,'published messages are immutable'); END"))
    (.assertEqual self (self.paired grant) [None None] "Both real lookups must miss before either checked program posts")
    (setv notices (self.inbox self.public self.newer) ref (self.check-finding notices 2)
          child (self.last-id) page (self.page self.newer))
    (.assertIn self "usage-finding" (str page))
    (self.assert-thread child self.old)
    (for [secret [private-prompt private-reply private-mail (str self.journal.path)]]
      (.assertNotIn self secret (+ (str page) (str notices))))
    (.close self.db)
    (setv self.db (open-mail self.path (rb.board-identity self.backend)))
    (.addCleanup self self.db.close)
    (self.successful self.public grant)
    (.assertEqual self (self.last-id) child)
    (.assertEqual self (self.inbox self.public self.newer) notices)
    (.assertEqual self (self.page self.newer) page)
    (self.successful self.other (self.grant self.other self.other-id))
    (self.check-finding (self.inbox self.other child) 2)
    (.assertEqual self (self.page self.newer) page)
    (self.record-check "reproduce" "error")
    (self.successful self.public grant)
    (.assertNotEqual self (self.check-finding (self.inbox self.public child) 3) ref)
    (self.assert-thread (self.last-id) self.old))

  (defn test_invalid_explicit_scope_never_falls_back [self]
    (for [grant [(self.grant self.public (+ self.newer 100)) (self.grant self.public self.private-id)
                  (self.grant self.public self.other-id) (self.grant self.other self.old)
                  #((/ self.root "not-the-run") self.reviewer (source-of self.public) self.old)]]
      (try (self.execute-review self.public grant)
           (except [[ValueError PermissionError]] None))
      (.assertEqual self (self.last-id) self.newer "Invalid scope must not publish, even at the root or latest post")))

  (defn test_generic_three_part_grant_still_publishes_without_parent [self]
    (self.successful self.other (self.grant self.other))
    (self.check-finding (self.inbox self.other self.newer) 2)
    (.assertEqual self (self.inbox self.public self.newer) [])))