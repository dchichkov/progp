"""Durable blocker triage through the real private mailbox."""
(import os unittest)
(import contextlib [closing])
(import tempfile [TemporaryDirectory])
(import unittest.mock [patch])
(import agent_forms [source-of])
(import identity)
(import mail_store)

(defclass PrivateBlockerTriageTest [unittest.TestCase]
  (defn test_durable_private_blocker_triage [self]
    (setv issues (getattr identity (hy.mangle "open-issues") None)
          resolve (getattr identity (hy.mangle "resolve-issue!") None))
    (.assertTrue self (callable issues) "identity.open-issues is missing")
    (.assertTrue self (callable resolve) "identity.resolve-issue! is missing")
    (with [state (TemporaryDirectory)
           _ (patch.dict os.environ {"XDG_STATE_HOME" state})]
      (setv supervisor (identity.principal)
            worker (identity.principal)
            other-worker (identity.principal)
            outsider (identity.principal)
            title "Publish release notes"
            reason "Waiting for the final version"
            decision "Use the \"stable\" version\nNotify the release team."
            old (identity.send-private! worker supervisor.address `(blocked ~title ~reason))
            unrelated (identity.send-private! worker supervisor.address '(note "not a blocker")))
      (identity.send-private! worker supervisor.address '(blocked "missing reason"))
      (identity.send-private! worker supervisor.address '(blocked "wrong reason type" 42))
      (for [n (range 9)]
        (identity.send-private! worker supervisor.address `(note ~n)))
      (setv recent (identity.send-private! other-worker supervisor.address '(blocked "Update index" "Missing input")))
      (with [db (closing (identity.open-inbox supervisor)) _ db]
        (mail_store.send! db "test/unrelated-parented-reply" supervisor.address worker.address '(ack "seen") old)
        (mail_store.send! db "test/unrelated-resolution" worker.address supervisor.address '(resolved "not an authorized resolution") recent))
      (setv old-form (hy.as-model `(issue ~old ~worker.address ~title ~reason))
            recent-form (hy.as-model `(issue ~recent ~other-worker.address "Update index" "Missing input")))
      (.assertEqual self (issues supervisor) [old-form recent-form])
      (.assertEqual self (issues outsider) [])
      (for [[actor id text] [[outsider old decision] [worker old decision]
                              [supervisor unrelated decision] [supervisor 0 decision]
                              [supervisor -1 decision] [supervisor (str old) decision]
                              [supervisor True decision] [supervisor old "  \t\n"]]]
        (with [sub (.subTest self :actor actor.address :id id :decision text)]
          (with [rejected (.assertRaises self #(ValueError PermissionError TypeError))]
            (resolve actor id text))))
      (.assertEqual self (issues supervisor) [old-form recent-form])
      (setv reply (resolve supervisor old decision))
      (.assertIs self (type reply) int)
      (.assertGreater self reply 0)
      (setv reopened (identity.principal supervisor.address))
      (.assertEqual self (issues reopened) [recent-form])
      (.assertEqual self (resolve reopened old decision) reply)
      (with [rejected (.assertRaises self #(ValueError PermissionError TypeError))]
        (resolve reopened old "A different decision"))
      (with [rejected (.assertRaises self #(ValueError PermissionError TypeError))]
        (resolve outsider old decision))
      (.assertEqual self (issues reopened) [recent-form])
      (with [db (closing (identity.open-inbox reopened))]
        (.assertEqual self
          (.fetchall (.execute db "SELECT id, sender, destination, parent FROM messages WHERE body=?" [(source-of `(resolved ~decision))]))
          [#(reply supervisor.address (hy.repr worker.address) old)])))))
