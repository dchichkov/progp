"Host-bound coder identities. Articoder sees an address and its own direct mail."
(import os)
(import collections [namedtuple])
(import contextlib [closing contextmanager])
(import contextvars [ContextVar])
(import pathlib [Path])
(import uuid [uuid4])
(import owners [owner-address])

(setv Principal (namedtuple "Principal" "address mailbox namespace")
      current (ContextVar "articoder_principal" :default None))

(defn state-directory []
  (/ (Path (or (os.environ.get "XDG_STATE_HOME") (/ (Path.home) ".local" "state"))) "articoder"))

(defn fresh-address [[role "coder"]]
  f"{role}-{(. (uuid4) hex)}@progp.test")

(defn principal [[address None] [backend "local"]]
  (when (not (and backend (= (. (Path backend) name) backend) (not (.startswith backend "."))))
    (raise (ValueError "Expected a mailbox backend name.")))
  (Principal (owner-address (or address (fresh-address)))
             (/ (state-directory) "mail" (+ backend ".sqlite3"))
             (+ "articoder-private-mail-v1/" backend)))

(defn resident [repo]
  (when (not (in :principal repo))
    (setv (get repo :principal) (or (.get current) (principal))))
  (get repo :principal))

(defn [contextmanager] acting [who]
  (setv token (.set current who))
  (try (yield who) (finally (.reset current token))))

(defn open-inbox [who]
  (import mail_store [open-mail])
  (.mkdir who.mailbox.parent :parents True :exist-ok True :mode 0o700)
  (open-mail who.mailbox who.namespace))

(defn private-mail [who]
  (import mail_store [fields notice])
  (when (not (.exists who.mailbox)) (return []))
  (with [db (closing (open-inbox who))]
    (setv route (hy.repr who.address)
          rows (.fetchall (.execute db
            f"SELECT {fields} FROM messages m WHERE m.destination=? ORDER BY m.id DESC LIMIT 8"
            [route])))
    (lfor row (reversed rows) (hy.read (notice row)))))

(defn _issue-body [source head size]
  (try
    (setv forms (list (hy.read-many source)))
    (except [[ValueError hy.errors.HySyntaxError]] (return None)))
  (when (= (len forms) 1)
    (setv form (get forms 0))
    (when (and (isinstance form hy.models.Expression)
               (= (len form) (+ size 1))
               (= (get form 0) (hy.models.Symbol head))
               (all (gfor value (cut form 1 None) (and (isinstance value hy.models.String) (.strip value)))))
      (cut form 1 None))))

(defn _resolution-event [ident]
  f"private-blocker/resolve/{ident}")

(defn open-issues [who]
  "List unresolved private blockers addressed to this principal, oldest first."
  (import mail_store [fields])
  (when (not (.exists who.mailbox)) (return []))
  (setv route (hy.repr who.address) issues [])
  (with [db (closing (open-inbox who))]
    (for [[ident sender destination source parent reply-sender reply-route reply] (.execute db
      (+ f"SELECT {fields},r.sender,r.destination,r.body FROM messages m "
         "LEFT JOIN messages r ON r.event=? || m.id AND r.parent=m.id "
         "WHERE m.destination=? ORDER BY m.id")
      [(_resolution-event "") route])]
      (setv blocker (_issue-body source "blocked" 2))
      (when blocker
        (setv worker (owner-address sender))
        (when (not (and (= reply-sender who.address) (= reply-route (hy.repr worker))
                        reply (_issue-body reply "resolved" 1)))
          (setv [title reason] blocker)
          (.append issues (hy.as-model `(issue ~ident ~worker ~title ~reason)))))))
  issues)

(defn resolve-issue! [who ident decision]
  "Resolve an addressed blocker; only identical retries reuse the reply ID."
  (import mail_store [send!])
  (when (or (not (or (is (type ident) int) (isinstance ident hy.models.Integer))) (not (<= 1 ident 9223372036854775807)))
    (raise (ValueError "Expected a positive mail ID.")))
  (setv ident (int ident))
  (when (not (and (isinstance decision str) (.strip decision)))
    (raise (ValueError "Expected a nonblank decision.")))
  (when (not (.exists who.mailbox))
    (raise (ValueError "No blocker with that ID in this inbox.")))
  (setv route (hy.repr who.address))
  (with [db (closing (open-inbox who)) _ db]
    (.execute db "BEGIN IMMEDIATE")
    (setv row (.fetchone (.execute db
      "SELECT sender,body FROM messages WHERE id=? AND destination=?" [ident route])))
    (when (not (and row (_issue-body (get row 1) "blocked" 2)))
      (raise (ValueError "No blocker with that ID in this inbox.")))
    (send! db (_resolution-event ident) who.address (owner-address (get row 0)) `(resolved ~decision) ident)))

(defn send-private! [who destination body [event None]]
  (import mail_store [send!])
  (with [db (closing (open-inbox who)) _ db]
    (send! db (or event (+ "dm/" (. (uuid4) hex))) who.address (owner-address destination) body)))
