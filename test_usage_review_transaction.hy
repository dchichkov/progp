(import hy re sqlite3 unittest)
(import proc prog_library)
(import agent_forms [source-of])
(import test_threaded_run_review [ThreadFixture])

(defclass SuppliedConnection [ThreadFixture]
  (defn setUp [self]
    (ThreadFixture.setUp self)
    (setv self.route (source-of self.public))
    ;; Use the ordinary worker connection contract, but retain the connection
    ;; so its caller can decide the outcome of its own transaction.
    (setv self.host (sqlite3.connect self.path :timeout 0))
    (.addCleanup self self.host.close)
    (.execute self.host "PRAGMA foreign_keys=ON")
    (with [self.host]
      (.execute self.host "DELETE FROM members WHERE topic=? AND actor=?" [self.route self.reviewer]))
    (.execute self.db "PRAGMA busy_timeout=0"))

  (defn admit [self]
    (.execute self.host "INSERT INTO members(topic,actor) VALUES (?,?)" [self.route self.reviewer]))

  (defn membership [self db]
    (.fetchone (.execute db "SELECT 1 FROM members WHERE topic=? AND actor=?" [self.route self.reviewer])))

  (defn additions [self db]
    (.fetchall (.execute db "SELECT sender,destination,parent FROM messages WHERE id>? ORDER BY id" [self.newer])))

  (defn run-grant [self suffix]
    (setv bind (getattr prog_library (hy.mangle "usage-review-run-bindings") None))
    (.assertTrue self (callable bind) "Missing checked usage-review binding")
    (setv caps (bind (self.open-journal) self.host self.reviewer self.public (self.grant self.public #* suffix)))
    (proc.observe (proc.launch (prog_library.library "usage-review" caps) [])))

  (defn allow [self suffix]
    (try (setv result (self.run-grant suffix))
         (except [e Exception] (.fail self f"Checked usage-review raised {e!r}")))
    (.assertTrue self (= (get result "status") "done") (str result)))

  (defn expect-row [self db parent]
    (.assertEqual self (self.additions db) [#(self.reviewer self.route parent)])))

(defclass FixturePreflight [SuppliedConnection]
  (defn test_committed_reviewer_on_supplied_worker_connection [self]
    (self.admit)
    (.assertEqual self (self.membership self.host) #(1))
    (.assertIsNone self (self.membership self.db))
    (.commit self.host)
    (.assertEqual self (self.membership self.db) #(1))
    (self.allow [self.old])
    (self.expect-row self.db self.old)
    (self.check-finding (self.inbox self.public self.newer) 2)))

(defclass ReviewTransactionTest [SuppliedConnection]
  (defn pending [self suffix parent]
    (for [commit [False True]]
      (self.admit)
      (self.allow suffix)
      (.assertEqual self (self.membership self.host) #(1))
      (self.expect-row self.host parent)
      (.assertIsNone self (self.membership self.db) "Reviewer committed the pending membership")
      (.assertEqual self (self.additions self.db) [] "Finding visible before host commit")
      (if commit (.commit self.host) (.rollback self.host))
      (for [db [self.host self.db]]
        (.assertEqual self (self.membership db) (if commit #(1) None))
        (if commit (self.expect-row db parent) (.assertEqual self (self.additions db) []))))
    (self.check-finding (self.inbox self.public self.newer) 2))

  (defn test_pending_root [self] (self.pending [] None))
  (defn test_pending_exact_reply [self] (self.pending [self.old] self.old))

  (defn reject [self parent]
    (self.admit)
    (try (self.run-grant [parent])
         (except [[ValueError PermissionError]] None)
         (except [e Exception] (.fail self f"Unexpected rejection: {e!r}")))
    (.assertEqual self (self.membership self.host) #(1) "Rejected review rolled back its caller's write")
    (.assertIsNone self (self.membership self.db) "Rejected review committed its caller's write")
    (.assertEqual self (self.additions self.host) [])
    (.commit self.host)
    (.assertEqual self (self.membership self.db) #(1))
    (.assertEqual self (self.additions self.db) []))

  (defn test_private_parent [self] (self.reject self.private-id))
  (defn test_wrong_topic_parent [self] (self.reject self.other-id))

  (defn check-lock [self deferred]
    (self.admit)
    (.commit self.host)
    (when deferred (.execute self.host "BEGIN DEFERRED"))
    (setv reads [] writes [])
    (defn trace [sql]
      ;; Ignore quoted data (including event keys). Probe only before the
      ;; first message insert, not during subsequent subscriber delivery.
      (setv q (.lower (re.sub "'(?:''|[^'])*'" "''" sql)))
      (when (re.search r"^\s*insert\b.*\binto\s+messages\b" q) (.append writes True))
      (when (and (not writes) (.startswith (.lstrip q) "select"))
        (setv kind (cond (re.search r"\bmembers\b" q) "member"
                         (and (re.search r"\bmessages\b" q)
                              (re.search (+ r"\b" (str self.old) r"\b") q)) "parent"
                         True None))
        (when kind
          (try (.execute self.db "BEGIN IMMEDIATE")
               (except [e sqlite3.OperationalError]
                 (.append reads #(kind (getattr e "sqlite_errorcode" (str e)))))
               (else (.rollback self.db) (.append reads #(kind "acquired")))))))
    (.set-trace-callback self.host trace)
    (try (self.allow [self.old]) (finally (.set-trace-callback self.host None)))
    (self.expect-row self.host self.old)
    ;; Earlier binding and evidence reads may be unlocked. A membership
    ;; recheck must also occur under the lock before publication.
    (.assertIn self #("member" sqlite3.SQLITE_BUSY) reads)
    (.assertEqual self (set (lfor [kind lock] reads :if (= kind "parent") lock)) #{sqlite3.SQLITE_BUSY} (str reads))
    (if deferred
        (do (.assertEqual self (self.additions self.db) [])
            (.rollback self.host)
            (.assertEqual self (self.additions self.host) []))
        (self.expect-row self.db self.old)))

  (defn test_writer_locks_scope_checks [self] (self.check-lock False))
  (defn test_deferred_host_locks_scope_checks [self] (self.check-lock True)))