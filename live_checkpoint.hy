"""Persistent snapshots and single-use recovery claims on a releases store."""

(import hashlib json uuid)

(setv _VERSION 1)


(defn _require-id [value label]
  (when (not (and (is (type value) str) value))
    (raise (ValueError f"Expected a nonempty {label} ID."))))


(defn _require-idle [db]
  (when db.in-transaction
    (raise (RuntimeError "Checkpoint writes require an idle SQLite connection."))))


(defn _check-json [value]
  ;; json.dumps alone would silently coerce tuples and non-string object keys.
  (setv kind (type value))
  (cond
    (is kind list)
    (for [item value] (_check-json item))
    (is kind dict)
    (for [[key item] (.items value)]
      (when (is-not (type key) str)
        (raise (ValueError "JSON object keys must be strings.")))
      (_check-json item))
    (not (or (is value None) (in kind #(str int float bool))))
    (raise (ValueError "Expected a JSON value."))))


(defn _json-text [value]
  (json.dumps value :ensure-ascii True :allow-nan False :separators #("," ":")))


(defn _encode [value]
  (try
    (_check-json value)
    (_json-text value)
    (except [RecursionError]
      (raise (ValueError "JSON value is cyclic or too deeply nested.")))))


(defn _decode [text]
  ;; The encoder's round trip also rejects duplicate keys and nonfinite values.
  (try
    (setv value (json.loads text))
    (when (!= text (_json-text value))
      (raise (ValueError "Invalid stored JSON encoding.")))
    value
    (except [[TypeError ValueError RecursionError]]
      (raise (ValueError "Corrupt checkpoint JSON.")))))


(defn _digest [parts]
  (.hexdigest (hashlib.sha256 (.encode (_json-text parts) "ascii"))))


(defclass Checkpoints []
  "Store completed effect traces and an append-only candidate history."

  (defn __init__ [self db [initialize True]]
    (setv self._db db)
    (when (not initialize) (return))
    (_require-idle db)
    (with [db]
      (.execute db "BEGIN IMMEDIATE")
      (.execute db "CREATE TABLE IF NOT EXISTS live_checkpoints (
        id TEXT NOT NULL PRIMARY KEY,
        version INTEGER NOT NULL,
        revision TEXT NOT NULL,
        checkpoint TEXT NOT NULL,
        effects TEXT NOT NULL,
        contract TEXT NOT NULL,
        checksum TEXT NOT NULL,
        spent INTEGER NOT NULL DEFAULT 0 CHECK (spent IN (0, 1)))")
      (.execute db "CREATE TABLE IF NOT EXISTS live_checkpoint_candidates (
        seq INTEGER PRIMARY KEY,
        checkpoint_id TEXT NOT NULL REFERENCES live_checkpoints(id),
        candidate_id TEXT NOT NULL,
        evidence TEXT NOT NULL,
        checksum TEXT NOT NULL)")
      (.execute db "CREATE INDEX IF NOT EXISTS live_checkpoint_candidate_order
                    ON live_checkpoint_candidates(checkpoint_id, seq)"))
    None)

  (defn save [self revision payload effects contract]
    "Save a snapshot pinned to a revision ID and return a fresh checkpoint ID."
    (_require-id revision "revision")
    (when (is-not (type effects) list)
      (raise (ValueError "Expected an ordered JSON array of completed effects.")))
    (setv db self._db
          ident (. (uuid.uuid4) hex)
          checkpoint-text (_encode payload)
          effects-text (_encode effects)
          contract-text (_encode contract)
          checksum (_digest ["live-checkpoint" _VERSION ident revision
                             checkpoint-text effects-text contract-text]))
    (_require-idle db)
    (with [db]
      (.execute db "BEGIN IMMEDIATE")
      (.execute db "INSERT INTO live_checkpoints
        (id,version,revision,checkpoint,effects,contract,checksum) VALUES (?,?,?,?,?,?,?)"
        [ident _VERSION revision checkpoint-text effects-text contract-text checksum]))
    ident)

  (defn _load [self ident]
    (setv row (.fetchone (.execute self._db
      "SELECT version,revision,checkpoint,effects,contract,checksum,spent
       FROM live_checkpoints WHERE id=?" [ident])))
    (when (is row None)
      (raise (ValueError f"Unknown checkpoint ID: {ident}")))
    (setv [version revision checkpoint effects contract checksum spent] row)
    (when (or (is-not (type version) int) (!= version _VERSION))
      (raise (ValueError "Incompatible checkpoint version.")))
    (when (not (and (is (type spent) int) (in spent #(0 1)) revision
                    (all (gfor field [revision checkpoint effects contract]
                           (is (type field) str)))
                    (= checksum (_digest ["live-checkpoint" version ident revision
                                          checkpoint effects contract]))))
      (raise (ValueError "Corrupt checkpoint row.")))
    (setv trace (_decode effects))
    (when (is-not (type trace) list)
      (raise (ValueError "Corrupt checkpoint effect trace.")))
    {"id" ident "revision" revision "checkpoint" (_decode checkpoint)
       "spent" (bool spent) "effects" trace "contract" (_decode contract)
       "last_effect" (if trace (get trace -1) None) "candidates" []})

  (defn _report [self ident]
    (setv report (self._load ident))
    (for [[candidate-id evidence checksum] (.execute self._db
      "SELECT candidate_id,evidence,checksum FROM live_checkpoint_candidates
       WHERE checkpoint_id=? ORDER BY seq" [ident])]
      (_require-id candidate-id "candidate")
      (when (not (and (is (type evidence) str)
                      (= checksum (_digest ["live-checkpoint-candidate" _VERSION
                                            ident candidate-id evidence]))))
        (raise (ValueError "Corrupt checkpoint candidate evidence.")))
      (.append (get report "candidates")
        {"candidate_id" candidate-id "evidence" (_decode evidence)}))
    report)

  (defn inspect [self ident]
    "Read a detached report without spending the checkpoint."
    (_require-id ident "checkpoint")
    (setv db self._db)
    ;; Read the snapshot and its candidate history in the same transaction.
    ;; If the caller already owns a transaction, do not end it.
    (when db.in-transaction
      (return (self._report ident)))
    (with [db]
      (.execute db "BEGIN")
      (setv report (self._report ident)))
    report)

  (defn record [self ident candidate-id evidence]
    "Append an attempt, whether or not its checks passed."
    (_require-id ident "checkpoint")
    (_require-id candidate-id "candidate")
    (setv db self._db
          text (_encode evidence)
          checksum (_digest ["live-checkpoint-candidate" _VERSION ident candidate-id text]))
    (_require-idle db)
    (with [db]
      (.execute db "BEGIN IMMEDIATE")
      (self._load ident)
      (.execute db "INSERT INTO live_checkpoint_candidates
        (checkpoint_id,candidate_id,evidence,checksum) VALUES (?,?,?,?)"
        [ident candidate-id text checksum]))
    None)

  (defn claim [self ident]
    "Validate and spend the checkpoint atomically before returning its report."
    (_require-id ident "checkpoint")
    (setv db self._db)
    (_require-idle db)
    (with [db]
      (.execute db "BEGIN IMMEDIATE")
      (setv report (self._report ident))
      (when (get report "spent")
        (raise (ValueError "Checkpoint has already been spent.")))
      (setv changed (.execute db
        "UPDATE live_checkpoints SET spent=1 WHERE id=? AND spent=0" [ident]))
      (when (!= changed.rowcount 1)
        (raise (ValueError "Checkpoint could not be claimed."))))
    report)

  (defn operations [self]
    {"inspect" self.inspect}))
