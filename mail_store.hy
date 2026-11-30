(import hy sqlite3)
(import contextlib [contextmanager])
(import abstract.mail [matches?])
(import agent_forms [source-of])

(defn open-mail [path identity]
  (setv db (sqlite3.connect path :timeout 15))
  (.execute db "PRAGMA foreign_keys=ON")
  (try
    (.executescript db "
      CREATE TABLE IF NOT EXISTS run (singleton INTEGER PRIMARY KEY CHECK(singleton=1), identity TEXT NOT NULL);
      CREATE TABLE IF NOT EXISTS members (topic TEXT, actor TEXT, PRIMARY KEY(topic,actor));
      CREATE TABLE IF NOT EXISTS subscriptions (topic TEXT, actor TEXT, pattern TEXT,
        PRIMARY KEY(topic,actor,pattern), FOREIGN KEY(topic,actor) REFERENCES members);
      CREATE TABLE IF NOT EXISTS turns (name TEXT PRIMARY KEY, actor TEXT NOT NULL, prompt TEXT NOT NULL, receipt TEXT);
      CREATE TABLE IF NOT EXISTS messages (id INTEGER PRIMARY KEY, sender TEXT NOT NULL, destination TEXT NOT NULL,
        body TEXT NOT NULL, parent INTEGER REFERENCES messages, event TEXT UNIQUE NOT NULL);
      CREATE TABLE IF NOT EXISTS inbox (actor TEXT, message INTEGER REFERENCES messages,
        turn TEXT REFERENCES turns, PRIMARY KEY(actor,message));")
    (with [db]
      (.execute db "INSERT OR IGNORE INTO run VALUES (1,?)" [identity])
      (when (!= #(identity) (.fetchone (.execute db "SELECT identity FROM run")))
        (raise (ValueError "This mailbox belongs to another review or backend."))))
    (except [Exception] (.close db) (raise)))
  db)

(defn subscribe! [db actor topic pattern]
  ;; Only the host grants membership. The foreign key enforces it for subscriptions.
  (.execute db "INSERT OR IGNORE INTO subscriptions VALUES (?,?,?)"
            [(source-of topic) actor (source-of pattern)]))

(defn member? [db actor topic]
  (bool (.fetchone (.execute db "SELECT 1 FROM members WHERE topic=? AND actor=?" [topic actor]))))

(defn send! [db event sender destination body [parent None] * [notify #()]]
  "Append and enqueue inside the caller's write transaction."
  (setv body (hy.as-model body) route (source-of destination) source (source-of body)
        topic? (isinstance destination hy.models.Expression)
        existing (.fetchone (.execute db "SELECT id,sender,destination,body,parent FROM messages WHERE event=?" [event])))
  (when existing
    (when (!= (cut existing 1 None) #(sender route source parent))
      (raise (ValueError "A committed send cannot change on retry.")))
    (return (get existing 0)))
  (if topic?
    (do (when (not (member? db sender route)) (raise (ValueError "Sender is outside this board.")))
        (setv recipients (set notify))
        (for [actor recipients]
          (when (not (member? db actor route)) (raise (ValueError f"Owner {actor} is outside this board."))))
        (.update recipients (gfor [actor pattern] (.execute db "SELECT actor,pattern FROM subscriptions WHERE topic=?" [route])
                                  :if (matches? (hy.read pattern) body) actor)))
    (setv recipients [(str destination)]))
  (setv ident (. (.execute db "INSERT INTO messages(sender,destination,body,parent,event) VALUES (?,?,?,?,?)"
                           [sender route source parent event]) lastrowid))
  (.executemany db "INSERT INTO inbox(actor,message) VALUES (?,?)" (gfor actor recipients #(actor ident)))
  ident)

(defn [contextmanager] mail-write [db]
  "Commit a standalone write, or leave its outcome to the enclosing transaction."
  (.execute db "SAVEPOINT mail_write")
  (try
    ;; A savepoint alone is deferred. Acquire the write lock before checking scope.
    (.execute db "UPDATE members SET actor=actor WHERE 0")
    (yield)
    (.execute db "RELEASE mail_write")
    (except [BaseException]
      (when db.in-transaction
        (.execute db "ROLLBACK TO mail_write")
        (.execute db "RELEASE mail_write"))
      (raise))))

(setv _unthreaded (object))

(defn publish-topic! [db authorize event sender topic body [parent _unthreaded]]
  "Recheck the caller's topic authorization under the write lock. Only an omitted parent means a root post."
  (with [(mail-write db)]
    (authorize)
    (when (is-not parent _unthreaded)
      (when (not (and (isinstance parent int) (not (isinstance parent bool))
                      (<= -9223372036854775808 parent 9223372036854775807)
                      (.fetchone (.execute db "SELECT 1 FROM messages WHERE id=? AND destination=?"
                                          [parent (source-of topic)]))))
        (raise (ValueError "Reply parent is not on the authorized review topic."))))
    (send! db event sender topic body (if (is parent _unthreaded) None parent))))

(defn _signal-route [db topic parent]
  (setv route (when (and (isinstance topic hy.models.Expression) topic (= (get topic 0) 'topic))
                (source-of topic)))
  (when (not (and (is-not route None)
                  (isinstance parent int) (not (isinstance parent bool))
                  (<= 1 parent 9223372036854775807)
                  (.fetchone (.execute db "SELECT 1 FROM messages WHERE id=? AND destination=?"
                                      [parent route]))))
    (raise (ValueError "Signal parent is not on this public topic.")))
  route)

(defn signal-log? [db]
  (.fetchone (.execute db "SELECT 1 FROM sqlite_master WHERE type='table' AND name='signal_events'")))

(defn signal-event [db event]
  (when (and (is-not event None) (signal-log? db))
    (.fetchone (.execute db "SELECT id,topic,parent,actor,mark FROM signal_events WHERE event=?" [event]))))

(defn record-signal! [db authorize event actor topic parent mark]
  "Append a public signal and return its original position in the immutable log."
  (with [(mail-write db)]
    (authorize)
    (setv route (_signal-route db topic parent))
    (when (not (and (in (type mark) #(str hy.models.String))
                    (in (str mark) #("+1" "-1" "+λ"))))
      (raise (ValueError "Expected a signal mark of +1, -1, or +λ.")))
    (setv mark (str mark))
    (.execute db "CREATE TABLE IF NOT EXISTS signal_events (
      id INTEGER PRIMARY KEY, event TEXT NOT NULL UNIQUE,
      topic TEXT NOT NULL, parent INTEGER NOT NULL REFERENCES messages(id),
      actor TEXT NOT NULL, mark TEXT NOT NULL CHECK(mark IN ('+1','-1','+λ')))")
    (.execute db "CREATE INDEX IF NOT EXISTS signal_events_post ON signal_events(topic,parent)")
    (setv payload #(route parent actor mark) old (signal-event db event))
    (when old
      (when (!= (cut old 1 None) payload) (raise (ValueError "A committed signal cannot change on retry.")))
      (return (get old 0)))
    (. (.execute db "INSERT INTO signal_events(event,topic,parent,actor,mark) VALUES (?,?,?,?,?)"
                 [event #* payload]) lastrowid)))

(defn signal-tally [db topic parent * [through 9223372036854775807]]
  "Count through a signal's log position for a receipt, or through the latest event for a live read."
  (setv route (_signal-route db topic parent) votes {} offers (set))
  (when (signal-log? db)
    ;; The first vote seen for an actor is the newest; offers are independent.
    (for [[actor mark] (.execute db "SELECT actor,mark FROM signal_events
                                     WHERE topic=? AND parent=? AND id<=? ORDER BY id DESC" [route parent through])]
      (if (= mark "+λ")
        (.add offers actor)
        (.setdefault votes actor mark))))
  (setv marks (list (.values votes)) up (.count marks "+1") down (.count marks "-1")
        volunteers (sorted offers))
  (hy.as-model `(tally ~parent :up ~up :down ~down :score ~(- up down)
                       :pledges ~(len volunteers) :volunteers ~volunteers)))

(defn notice [row [excerpt False]]
  (setv [ident sender destination body parent] row
        encoded (if excerpt (.encode body "utf-8") b"")
        shortened (> (len encoded) 900))
  (source-of (hy.as-model
    `(notice ~ident :from ~sender :to ~(hy.read destination) :in-reply-to ~parent
       ~(if shortened :body-excerpt :body)
       ~(if shortened (.decode (cut encoded 0 800) "utf-8" "ignore") (hy.read body))))))

(setv fields "m.id,m.sender,m.destination,m.body,m.parent")

(defn read-since [db actor destination cursor [pattern '_]]
  "Replay a topic or the caller's conversation with a peer. The cursor is a message ID."
  (when (or (is-not (type cursor) int) (< cursor 0)) (raise (ValueError "Expected a nonnegative message ID.")))
  (setv route (source-of destination) pattern (hy.as-model pattern))
  (if (isinstance destination hy.models.Expression)
      (do (when (not (member? db actor route)) (raise (ValueError "Reader is outside this board.")))
          (setv clause "m.destination=?" args [route]))
      (setv clause "((m.sender=? AND m.destination=?) OR (m.sender=? AND m.destination=?))"
            args [actor route (str destination) (source-of actor)]))
  (setv rows (list (.execute db f"SELECT {fields} FROM messages m WHERE {clause} AND m.id>? ORDER BY m.id"
                             [#* args cursor])))
  [(lfor row rows :if (matches? pattern (hy.read (get row 3))) (notice row))
   (if rows (get rows -1 0) cursor)])

(defn subscription-snapshot [db actor * [topic None] [shared None] [render None]]
  "Read a bounded newest-first snapshot under the actor's current public subscriptions."
  (import json)
  (setv scope "s.actor=?" args [actor])
  (when (is-not topic None)
    (+= scope " AND s.topic=?")
    (.append args topic))
  ;; The alternate reader is authorized for exactly one topic, never its entire feed.
  (when (is-not shared None)
    (setv scope (+ "(" scope ") OR (s.actor=? AND s.topic=?)"))
    (.extend args shared))
  ;; Keep messages outermost so SQLite can stream the descending message IDs.
  (setv rows (.execute db (+ f"SELECT {fields},s.pattern FROM messages m "
                            "CROSS JOIN subscriptions s ON s.topic=m.destination "
                            "CROSS JOIN members a ON a.topic=s.topic AND a.actor=s.actor "
                            "WHERE " scope " ORDER BY m.id DESC") args)
        notices [] last-id None remaining (- 4096 2))
  (for [row rows]
    (setv ident (get row 0))
    (when (and (!= ident last-id)
               (isinstance (hy.read (get row 2)) hy.models.Expression)
               (matches? (hy.read (get row 5)) (hy.read (get row 3))))
      (setv message (cut row 0 5)
            rendered (if render (render message) (notice message :excerpt True))
            ;; Budget the JSON string and separator, not just the Lisp source.
            size (+ (len (json.dumps rendered :ensure-ascii True)) (if notices 2 0)))
      (when (> size remaining) (break))
      (.append notices rendered)
      (setv last-id ident)
      (-= remaining size)
      (when (= (len notices) 8) (break))))
  notices)

(defn topic-event [db actor topic event]
  "Read the caller's own committed event in an authorized topic."
  (setv route (source-of topic))
  (when (not (and (isinstance topic hy.models.Expression) (member? db actor route)))
    (raise (ValueError "Reader is outside this board.")))
  (setv row (.fetchone (.execute db
    "SELECT body FROM messages WHERE event=? AND sender=? AND destination=?"
    [event actor route])))
  (if row (hy.read (get row 0)) None))

(defn turn-notices [db name]
  (lfor row (.execute db (+ f"SELECT {fields} FROM messages m JOIN inbox i ON i.message=m.id "
                            "WHERE i.turn=? ORDER BY m.id") [name]) (notice row)))

(defn prepare-turn! [db name actor render [message-id None]]
  "Freeze pending notices and the exact model input together; a retry reuses the snapshot."
  (with [db]
    (.execute db "BEGIN IMMEDIATE")
    (setv old (.fetchone (.execute db "SELECT actor,prompt FROM turns WHERE name=?" [name])))
    (when old
      (when (!= actor (get old 0)) (raise (ValueError "Turn belongs to another agent.")))
      (return (get old 1)))
    (.execute db "INSERT INTO turns(name,actor,prompt) VALUES (?,?, '')" [name actor])
    (cond
      (= message-id :empty) None
      (is message-id None)
      (.execute db "UPDATE inbox SET turn=? WHERE actor=? AND turn IS NULL" [name actor])
      True
      (when (!= 1 (. (.execute db "UPDATE inbox SET turn=? WHERE actor=? AND message=? AND turn IS NULL"
                                [name actor message-id]) rowcount))
        (raise (ValueError "The requested notice is unavailable for this turn."))))
    (setv notices (lfor source (turn-notices db name) (hy.read source))
          prompt (source-of (render notices)))
    (when (> (len (.encode prompt)) 98304) (raise (ValueError "Review context exceeds 96 KiB.")))
    (.execute db "UPDATE turns SET prompt=? WHERE name=?" [prompt name]))
  prompt)
