"Deliver desktop chat turns as Articoder direct mail; keep display text separate."
(require turn_forms [defturn])
(import hy)
(import contextlib [closing])
(import agent_forms [source-of])
(import audit [disposition model-call])
(import inference [standard])
(import mail_store [open-mail prepare-turn! send!])
(import project_forms [literal read-response])
(import turn_forms [check-reply turn-form])

(setv operator "operator@progp.test" agent "articoder@progp.test"
      policy (dict standard :cache_key "articoder-chat-v2" :document_context True))

(defturn chat [parent ref] agent
  "Answer the message whose reference is in the incoming notice. The dialogue supplies the display text. You are the Articoder programming-language prototype. Explicit clamp repair and operator requests have their own handlers."
  `(answer (text answer) (send! ~operator '(chat-reply (ref ~ref)) :in-reply-to ~parent)))

(defn post! [db event sender recipient body text [parent None]]
  (setv ident (send! db event sender recipient body parent))
  (.execute db "INSERT OR IGNORE INTO chat_text(message,text) VALUES (?,?)" [ident text])
  (when (!= #(text) (.fetchone (.execute db "SELECT text FROM chat_text WHERE message=?" [ident])))
    (raise (ValueError "A delivered chat message cannot change on retry.")))
  ident)

(defn post-question! [db key text]
  ;; Replaying an old send preserves its original parent even after more turns.
  (setv existing (.fetchone (.execute db "SELECT parent FROM messages WHERE event=?" [key]))
        previous (or existing (.fetchone (.execute db "SELECT id FROM messages ORDER BY id DESC LIMIT 1")))
        parent (when previous (get previous 0)))
  (post! db key operator agent `(chat-message (ref ~key)) text parent))

(defn open-chat [directory thread-id]
  (.mkdir directory :mode 0o700 :parents True :exist-ok True)
  (setv db (open-mail (/ directory (+ thread-id ".sqlite3")) (+ "chat:" thread-id)))
  (.execute db "CREATE TABLE IF NOT EXISTS chat_text(message INTEGER PRIMARY KEY REFERENCES messages,
                text TEXT NOT NULL, at INTEGER NOT NULL DEFAULT (strftime('%s','now')))")
  db)

(defn import-history! [db turns]
  ;; Older desktop versions and explicit operator commands have display history only.
  (for [record turns :if (= (get record "status") "completed")]
    (setv key (get record "id") reply-key (+ key "-reply"))
    (when (.fetchone (.execute db "SELECT id FROM messages WHERE event=?" [reply-key])) (continue))
    (setv user (next (gfor i (get record "items") :if (= (get i "type") "userMessage") i) None)
          answer (next (gfor i (get record "items") :if (= (get i "type") "agentMessage") i) None))
    (when (and user answer)
      (setv text (.join "\n" (gfor p (get user "content") :if (= (.get p "type") "text") (get p "text")))
            parent (post-question! db key text))
      (post! db reply-key agent operator `(chat-reply (ref ~reply-key)) (get answer "text") parent))))

(defn chat-input [db turn notices parent]
  (setv [message] (.fetchone (.execute db "SELECT text FROM chat_text WHERE message=?" [parent]))
        make-form (fn [recent] (turn-form turn notices `(dialogue ~@recent (message ~message))))
        remaining (- 98304 (len (.encode (source-of (make-form [])))))
        recent [])
  (when (< remaining 0) (raise (ValueError "The message exceeds the Articoder context window.")))
  (for [[question answer] (.execute db "
    WITH RECURSIVE chain(id,parent,sender) AS (
      SELECT id,parent,sender FROM messages WHERE id=?
      UNION ALL SELECT m.id,m.parent,m.sender FROM messages m JOIN chain c ON m.id=c.parent)
    SELECT q.text,a.text FROM chain r JOIN chat_text q ON q.message=r.parent
    JOIN chat_text a ON a.message=r.id WHERE r.sender=? ORDER BY r.id DESC" [parent agent])]
    (setv exchange `(exchange (user ~question) (assistant ~answer))
          size (+ 1 (len (.encode (source-of exchange)))))
    (when (> size remaining) (break))
    (.append recent exchange)
    (-= remaining size))
  (make-form (reversed recent)))

(defn respond [invoke directory thread-id key message turns]
  (with [db (closing (open-chat directory thread-id))]
    (with [db]
      (.execute db "BEGIN IMMEDIATE")
      (import-history! db turns)
      (setv parent (post-question! db key message)))
    (setv reply-key (+ key "-reply") turn (chat parent reply-key)
          delivered (fn [] (.fetchone (.execute db "
            SELECT t.text FROM messages m JOIN chat_text t ON t.message=m.id
            JOIN inbox i ON i.message=m.id
            WHERE m.event=? AND m.parent=? AND m.sender=? AND m.destination=? AND i.actor=?"
            [reply-key parent agent (source-of operator) operator])))
          prompt (prepare-turn! db key agent (fn [notices] (chat-input db turn notices parent)) parent)
          prior (delivered))
    (when prior (return (get prior 0)))
    (setv result (model-call invoke policy prompt turn.actor turn.name))
    (when (in "error" result) (raise (RuntimeError (get result "error"))))
    (try
      (setv form (read-response (get result "source") :mail True))
      (check-reply turn.pattern form)
      (setv [_ answer [_ recipient [_ body] _ correlation]] form)
      (with [db]
        (.execute db "BEGIN IMMEDIATE")
        (setv prior (delivered))
        (when (not prior)
          (setv ident (post! db reply-key agent (str recipient) body (literal answer) (int correlation)))
          (.execute db "UPDATE turns SET receipt=? WHERE name=?" [(str ident) key])))
      (except [error ValueError]
        (disposition invoke result "rejected" (str error))
        (raise)))
    (disposition invoke result (if prior "superseded" "committed"))
    (get (delivered) 0)))


(defn mail-exchanges [directory thread-id legacy-turns]
  "Replay completed request/reply pairs for this Desktop thread, importing older UI-only history."
  (with [db (closing (open-chat directory thread-id))]
    (with [db]
      (.execute db "BEGIN IMMEDIATE")
      (import-history! db legacy-turns))
    (list (.execute db "
      SELECT q.event,qt.text,rt.text,qt.at,rt.at FROM messages r
      JOIN messages q ON q.id=r.parent JOIN chat_text qt ON qt.message=q.id
      JOIN chat_text rt ON rt.message=r.id WHERE q.sender=? AND r.sender=? ORDER BY q.id"
      [operator agent]))))
