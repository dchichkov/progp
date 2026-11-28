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

(defn send-private! [who destination body [event None]]
  (import mail_store [send!])
  (with [db (closing (open-inbox who)) _ db]
    (send! db (or event (+ "dm/" (. (uuid4) hex))) who.address (owner-address destination) body)))
