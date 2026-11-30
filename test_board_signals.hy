(import hy sqlite3 unittest)
(import pathlib [Path])
(import tempfile [TemporaryDirectory])
(import agent_forms [source-of])
(import mail_store :as mail)

(setv zoe "zoe@progp.test" amy "amy@progp.test"
      topic '(topic "design") other '(topic "operations"))

(defn authorizer [db seen [allowed True]]
  (fn []
    (.append seen db.in-transaction)
    (when (not allowed) (raise (PermissionError "Fixture authorization denied")))))

(defn open-board [case path]
  (setv db (mail.open-mail (str path) "board-signal-developer@progp.test"))
  (case.addCleanup db.close)
  db)

(defn read-only-board [case path]
  (setv db (sqlite3.connect (+ (path.as-uri) "?mode=ro") :uri True))
  (case.addCleanup db.close)
  db)

(defn make-board [case]
  (setv tmp (TemporaryDirectory))
  (case.addCleanup tmp.cleanup)
  (setv path (/ (Path tmp.name) "board.sqlite3") db (open-board case path)
        seen [] allow (authorizer db seen))
  (with [db]
    (for [board [topic other] actor [zoe amy]]
      (.execute db "INSERT INTO members(topic,actor) VALUES (?,?)" [(source-of board) actor]))
    (mail.subscribe! db amy topic '_)
    (setv parent (mail.publish-topic! db allow "root" zoe topic '(post "Design"))
          sibling (mail.publish-topic! db allow "sibling" zoe topic '(post "Another design"))
          elsewhere (mail.publish-topic! db allow "other" zoe other '(post "Operations"))
          private (mail.send! db "private" zoe amy '(note "Private"))))
  [path db parent sibling elsewhere private seen])

(defn tables [db]
  (set (lfor [name] (.execute db "SELECT name FROM sqlite_master WHERE type='table' AND name NOT LIKE 'sqlite_%'") name)))

(defn mail-rows [db]
  (lfor table ["messages" "inbox" "turns"]
    (list (.execute db (+ "SELECT * FROM " table " ORDER BY rowid")))))

(defn expected [parent up down volunteers]
  (hy.as-model `(tally ~parent :up ~up :down ~down :score ~(- up down)
                       :pledges ~(len volunteers) :volunteers ~volunteers)))

(defclass FixturePreflight [unittest.TestCase]
  (defn test_generated_board [self]
    (setv [path db parent sibling elsewhere private seen] (make-board self)
          ro (read-only-board self path) reopened (open-board self path))
    (self.assertEqual seen [True True True])
    (self.assertTrue (mail.member? reopened amy (source-of other)))
    (self.assertEqual (list (.execute ro "SELECT id,destination FROM messages ORDER BY id"))
      [#(parent (source-of topic)) #(sibling (source-of topic))
       #(elsewhere (source-of other)) #(private (source-of amy))])
    (self.assertEqual (list (.execute reopened "SELECT actor,message FROM inbox ORDER BY message"))
      [#(amy parent) #(amy sibling) #(amy private)])
    (with [(self.assertRaises PermissionError)]
      (mail.publish-topic! db (authorizer db seen False) "denied-post" zoe topic '(post "Denied")))
    (self.assertEqual seen [True True True True])
    (self.assertFalse db.in-transaction)
    (self.assertEqual (mail-rows db) (mail-rows ro))))

(defclass BoardSignals [unittest.TestCase]
  (defn test_durable_public_tallies [self]
    (setv [path db parent sibling elsewhere private seen] (make-board self)
          record (getattr mail (hy.mangle "record-signal!") None)
          tally (getattr mail (hy.mangle "signal-tally") None))
    (self.assertTrue (callable record) "mail_store must expose record-signal!")
    (self.assertTrue (callable tally) "mail_store must expose signal-tally")
    (setv original-tables (tables db) original-mail (mail-rows db)
          zero (expected parent 0 0 []) ro (read-only-board self path))
    (self.assertEqual (tally ro topic parent) zero)
    (self.assertEqual (tables ro) original-tables)
    (.close ro)

    (.clear seen)
    (setv allow (authorizer db seen) deny (authorizer db seen False))
    (defn save [event actor board post mark]
      (record db allow event actor board post mark))
    (with [(self.assertRaises PermissionError)]
      (record db deny "denied-first" zoe topic parent "+1"))
    (self.assertEqual seen [True])
    (self.assertFalse db.in-transaction)
    (self.assertEqual (tables db) original-tables)

    (.execute db "BEGIN")
    (.execute db "INSERT INTO turns(name,actor,prompt) VALUES ('pending',?, 'caller write')" [zoe])
    (with [(self.assertRaises PermissionError)]
      (record db deny "denied-nested" zoe topic parent "+λ"))
    (self.assertTrue db.in-transaction)
    (self.assertEqual (.fetchone (.execute db "SELECT prompt FROM turns WHERE name='pending'"))
      #("caller write"))
    (self.assertEqual (tally db topic parent) zero)
    (self.assertEqual (tables db) original-tables)
    (save "rolled-back" zoe topic parent "+1")
    (self.assertEqual (tally db topic parent) (expected parent 1 0 []))
    (self.assertTrue db.in-transaction)
    (.rollback db)
    (self.assertEqual (tables db) original-tables)
    (self.assertEqual (tally db topic parent) zero)

    (.clear seen)
    (save "zoe-up" zoe topic parent "+1")
    (self.assertEqual seen [True])
    (save "zoe-offer" zoe topic parent "+λ")
    (self.assertEqual (tally db topic parent) (expected parent 1 0 [zoe]))
    (save "zoe-down" zoe topic parent "-1")
    (save "zoe-up" zoe topic parent "+1")
    (setv after-retry (expected parent 0 1 [zoe]))
    (self.assertEqual (tally db topic parent) after-retry)
    (with [(self.assertRaises ValueError)]
      (save "zoe-up" amy topic parent "-1"))
    (self.assertEqual (tally db topic parent) after-retry)
    (with [(self.assertRaises PermissionError)]
      (record db deny "denied-change" zoe topic parent "+1"))
    (self.assertEqual (tally db topic parent) after-retry)

    (for [[board post] [[other parent] [topic private] [amy private]
                         [topic (str parent)] [topic True] [topic (+ 100 private)]]]
      (with [(self.assertRaises ValueError)] (tally db board post))
      (with [(self.assertRaises ValueError)] (save "bad-parent" zoe board post "+1")))
    (for [mark ["+2" "1" "+λ "]]
      (with [(self.assertRaises ValueError)] (save "bad-mark" zoe topic parent mark)))
    (self.assertEqual (tally db topic parent) after-retry)
    (self.assertEqual (tally db topic sibling) (expected sibling 0 0 []))
    (self.assertEqual (tally db other elsewhere) (expected elsewhere 0 0 []))

    (save "amy-up" amy topic parent "+1")
    (save "amy-offer" amy topic parent "+λ")
    (save "zoe-offer-again" zoe topic parent "+λ")
    (save "sibling-up" zoe topic sibling "+1")
    (save "elsewhere-down" zoe other elsewhere "-1")
    (.close db)
    (setv reopened (open-board self path))
    (self.assertEqual (tally reopened topic parent) (expected parent 1 1 [amy zoe]))
    (self.assertEqual (tally reopened topic sibling) (expected sibling 1 0 []))
    (self.assertEqual (tally reopened other elsewhere) (expected elsewhere 0 1 []))
    (self.assertEqual (mail-rows reopened) original-mail)
    (setv logs (- (tables reopened) original-tables))
    (self.assertEqual (len logs) 1)
    (setv log (next (iter logs)) quoted (.replace log "\"" "\"\""))
    (self.assertEqual (.fetchone (.execute reopened (+ "SELECT count(*) FROM \"" quoted "\""))) #(8))
    (self.assertIsNotNone (.fetchone (.execute reopened
      "SELECT 1 FROM pragma_index_list(?) AS l JOIN pragma_index_info(l.name) AS i GROUP BY l.name HAVING count(*) >= 2"
      [log])))))