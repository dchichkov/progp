(import hy json re subprocess tempfile unittest)
(import pathlib [Path])
(import types [SimpleNamespace])
(import unittest.mock [patch])
(import agent_forms [source-of])
(import chat_agent [open-chat])
(import chat_inspection [inspect_expression])
(import mail_store [member? send!])
(import review_board [board board-file board-identity desktop-reader])

(defn seed-membership [case db route]
  ;; Seed the actual membership relation used by this journal.
  (setv statements [])
  (.set_trace_callback db statements.append)
  (try (case.assertFalse (member? db desktop-reader route))
    (finally (.set_trace_callback db None)))
  (setv lookup (next (gfor sql statements :if (and (in desktop-reader sql) (in route sql)) sql) None))
  (case.assertIsNotNone lookup "Expected a journal lookup for review membership")
  (setv relation (re.search r"(?i)\bfrom\s+([a-z_]\w*)" lookup)
        columns (lfor value [desktop-reader route]
          (re.search (+ r"(?i)\b([a-z_]\w*)\s*=\s*'" (re.escape value) "'") lookup)))
  (case.assertIsNotNone relation)
  (for [column columns] (case.assertIsNotNone column))
  (setv table (.group relation 1)
        names (.join ", " (lfor column columns (.group column 1))))
  (.execute db f"INSERT INTO {table} ({names}) VALUES (?, ?)" [desktop-reader route])
  (case.assertTrue (member? db desktop-reader route))
  table)

(defn make-board [case]
  (setv tmp (tempfile.TemporaryDirectory))
  (.addCleanup case tmp.cleanup)
  (setv root (.resolve (Path tmp.name)) backend "subscription")
  (subprocess.run ["git" "init" "-q" (str root)] :check True)
  (setv path (board-file root backend)
        db (open-chat path.parent path.stem)
        route (source-of board))
  (.addCleanup case db.close)
  (.execute db "UPDATE run SET identity=? WHERE singleton=1" [(board-identity backend)])
  (setv membership (seed-membership case db route)
        public [] direct [] relocated []
        private-route (source-of (hy.as-model "fixture-recipient@progp.test"))
        other-route (source-of '(topic "patches@progp.test" other))
        chat (open-chat (/ root "chats") "fixture-chat"))
  (.addCleanup case chat.close)
  (defn post [label [parent None] [destination None]]
    (send! db (+ "event/" label) desktop-reader board (hy.as-model label) parent)
    (setv id (get (.fetchone (.execute db "SELECT max(id) FROM messages")) 0))
    (if (is destination None)
      (.append public #(id label))
      (.append relocated #(id destination)))
    #(id label))
  (setv old (get (post "witness-old-opening") 0)
        first-reply (post "witness-keep-first" old))
  (.append direct first-reply)
  (post "witness-keep-descendant" (get first-reply 0))
  (setv newer (get (post "witness-new-opening") 0)
        private (get (post "witness-private-parent" None private-route) 0)
        off-topic (get (post "witness-off-topic-parent" None other-route) 0))
  (post "witness-keep-private-child" old private-route)
  (post "witness-keep-under-private" private)
  (post "witness-keep-under-off-topic" off-topic)
  (.append direct (post "witness-drop-direct" old))
  (for [i (range 12)]
    (post f"witness-keep-newer-{i}" newer)
    (when (= i 4)
      (for [j (range 6)] (post f"witness-keep-noise-{j}" newer)))
    (.append direct (post f"witness-keep-direct-{i}" old)))
  (for [[id destination] relocated]
    (.execute db "UPDATE messages SET destination=? WHERE id=?" [destination id]))
  (.commit db)
  (SimpleNamespace :root root :backend backend :db db :chat chat :route route
    :membership membership :public public :direct direct :old old :private private
    :off-topic off-topic))

(defn inspect-chat [fixture source]
  (with [(patch "chat_inspection.project_root" fixture.root)]
    (setv answer (inspect_expression source fixture.chat "fixture-chat" 1
      (SimpleNamespace :actor desktop-reader) {"model" "fixture-model"}
      fixture.backend False)))
  (if (isinstance answer str) (hy.read answer) answer))

(defn read-page [fixture cursor [needle None] [parent None]]
  (setv search (if (is needle None) "" (+ " " (json.dumps needle)))
        selector (if (is parent None) "" (+ " (parent " (json.dumps (str parent)) ")")))
  (inspect-chat fixture f"(eval (read-since {fixture.route} {cursor}{search}{selector}))"))

(defn named-forms [value name]
  (when (isinstance value #(hy.models.Expression hy.models.List list tuple))
    (when (and value (= (get value 0) (hy.models.Symbol name))) (yield value))
    (for [child value] (for [form (named-forms child name)] (yield form)))))

(defn advertises-parent-read? [menu]
  (for [call (named-forms menu "read-since")]
    (when (and (>= (len call) 4) (= (get call 1) board))
      (for [selector (named-forms (get call -1) "parent")]
        (when (and (= (len selector) 2) (isinstance (get selector 1) hy.models.String))
          (return True)))))
  False)

(defn assert-page [case answer expected incoming]
  (setv pages (list (named-forms answer "board")))
  (case.assertEqual (len pages) 1 (repr answer))
  (setv notices (list (named-forms (get pages 0) "notices"))
        cursors (list (named-forms (get pages 0) "cursor")))
  (case.assertEqual (len notices) 1)
  (case.assertEqual (len cursors) 1)
  (setv labels (lfor notice (cut (get notices 0) 1 None)
    (set (re.findall r"\bwitness-[a-z0-9-]+\b" (source-of notice)))))
  (case.assertEqual labels (lfor row expected #{(get row 1)}))
  (setv cursor-form (get (get cursors 0) 1))
  (case.assertIsInstance cursor-form hy.models.Integer)
  (setv outgoing (int cursor-form))
  (case.assertEqual outgoing (if expected (get (get expected -1) 0) incoming))
  outgoing)

(defn assert-ordinary-pages [case fixture]
  (for [needle [None "keep"]]
    (setv rows (lfor row fixture.public :if (or (is needle None) (in needle (get row 1))) row)
          cursor (assert-page case (read-page fixture 0 needle) (cut rows 0 5) 0))
    (assert-page case (read-page fixture cursor needle) (cut rows 5 10) cursor)))

(defclass FixturePreflight [unittest.TestCase]
  (defn test_seeded_board_cursor_and_search [self]
    (assert-ordinary-pages self (make-board self))))

(defclass ParentReadTest [unittest.TestCase]
  (defn test_advertised_read_pages_direct_public_replies_without_granting_access [self]
    (setv fixture (make-board self)
          menu (inspect-chat fixture "(inspect harness)"))
    (self.assertTrue (advertises-parent-read? menu)
      "(inspect harness) must advertise read-since with a trailing (parent \"post-id\") selector")
    (assert-ordinary-pages self fixture)
    (setv before (list (.iterdump fixture.db)))
    (for [needle [None "keep"]]
      (setv expected (lfor row fixture.direct :if (or (is needle None) (in needle (get row 1))) row)
            cursor fixture.old)
      (for [start (range 0 (len expected) 5)]
        (setv cursor (assert-page self (read-page fixture cursor needle fixture.old)
          (cut expected start (+ start 5)) cursor)))
      (assert-page self (read-page fixture cursor needle fixture.old) [] cursor))
    (setv diagnostics [])
    (for [id [999999 fixture.private fixture.off-topic]]
      (with [rejected (self.assertRaises ValueError)]
        (read-page fixture 0 None id))
      (setv message (str rejected.exception))
      (self.assertNotIn "witness-" message)
      (.append diagnostics (re.sub (+ r"\b" (str id) r"\b") "<requested-id>" message)))
    (self.assertEqual (len (set diagnostics)) 1 "Hidden parents must be indistinguishable from a missing parent")
    (self.assertEqual (list (.iterdump fixture.db)) before "Reading a parent must not write to the board")
    (setv table fixture.membership)
    (.execute fixture.db f"DELETE FROM {table}")
    (.commit fixture.db)
    (with [(self.assertRaises ValueError)]
      (read-page fixture 0 None fixture.old))
    (self.assertFalse (member? fixture.db desktop-reader fixture.route))))
