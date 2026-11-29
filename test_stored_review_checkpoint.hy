(import inspect json sqlite3 unittest)
(import contextlib [closing])
(import pathlib [Path])
(import tempfile [TemporaryDirectory])
(import proc releases)
(import prog_checkpoint [freeze thaw])
(import prog_eval [Need Suspension compile-prog read-prog])
(import prog_library [data])
(import prog_store [Space])

(setv reviewer-source "(defprog reviewer [candidate] (let [cutoff (open-review candidate)] (let [report (trial candidate)] (if (< report cutoff) False True))))"
      successor-source "(defprog reviewer [candidate] (let [report (trial candidate)] (if (< report 3) False True)))"
      decide-source "(defprog decide [candidate passed] (if passed \"approved by stored decide\" \"rejected by stored decide\"))"
      other-decide-source "(defprog decide [candidate passed] \"different decision revision\")")

(defn open-store-db [path] (releases.open-store path))

(defclass FixturePreflight [unittest.TestCase]
  (defn test-opens-the-actual-store [self]
    (with [folder (TemporaryDirectory) db (closing (open-store-db (/ (Path folder) "preflight.sqlite3")))]
      (setv space (Space db {}) pin (.commit space "(defprog simple [x] x)"))
      (.assertEqual self ((.load space pin.id) 13) 13))))

(defn review-caps [ledger cutoff]
  (defn opening [candidate]
    (with [log (open ledger "a" :encoding "utf-8")]
      (.write log (+ candidate "\n")))
    cutoff)
  {"open-review" opening
   "trial" (fn [candidate] (Need "trial" candidate))
   "<" (get data "<")})

(defclass StoredReviewCheckpointTest [unittest.TestCase]
  (defn test-stored-review-thaws-without-rerunning-its-prefix [self]
    (self.assertIn "resolve_revision" (getattr (inspect.signature thaw) "parameters")
      "Generic thaw must accept a resolver for the exact stored revision IDs.")
    (setv candidate "offline-application"
          source (.read-text (Path "reviewed.arti") :encoding "utf-8"))
    (with [directory (TemporaryDirectory)]
      (setv db-path (/ (Path directory) "reviews.sqlite3")
            drift-path (/ (Path directory) "drift.sqlite3")
            checkpoint-path (/ (Path directory) "pending.json")
            ledger (/ (Path directory) "opened.txt"))
      (with [db (closing (open-store-db db-path))]
        (setv store (Space db (review-caps ledger 7))
              reviewer (.commit store reviewer-source)
              decide (.commit store decide-source)
              reviewer-id reviewer.id
              decide-id decide.id
              root (compile-prog (read-prog source) data)
              running (proc.launch root [candidate reviewer decide])
              view (proc.observe running))
        (self.assertEqual (get view "status") "waiting" view)
        (self.assertEqual (get view "request" "name") "trial")
        (self.assertEqual (list (get view "request" "args")) [candidate])
        (setv pending (get running._wait 1)
              fuel (get (get (pending._continuation) 0) 0))
        (self.assertGreater fuel 0)
        (self.assertLess fuel root._fuel)
        (try
          (.write-text checkpoint-path (json.dumps (freeze pending root)) :encoding "utf-8")
          (except [error ValueError]
            (self.fail (+ "Cannot freeze a review waiting in a stored reviewer: " (str error)))))
        (self.assertTrue pending.pending "Freezing must not consume the live wait.")
        (db.commit))
      (self.assertEqual (.splitlines (.read-text ledger :encoding "utf-8")) [candidate])

      (setv serialized (.read-text checkpoint-path :encoding "utf-8"))
      (with [db (closing (open-store-db db-path))]
        (setv reopened (Space db (review-caps ledger 2))
              fresh-root (compile-prog (read-prog source) data)
              successor (.commit reopened successor-source)
              resolved [])
        (self.assertNotEqual successor.id reviewer-id)
        (.authorize reopened "local" "reviewer" "offline-review/v1" (fn [#* args] True))
        (.activate reopened "local" successor None)
        (setv active (.active reopened "local" "reviewer"))
        (self.assertIsNotNone active)
        (self.assertEqual active.id successor.id)

        (defn resolve-pinned [ident]
          (.append resolved ident)
          (.load reopened ident))

        (setv restored (thaw (json.loads serialized) fresh-root :resolve-revision resolve-pinned))
        (self.assertIsInstance restored Suspension)
        (self.assertEqual (set resolved) #{reviewer-id decide-id})
        (self.assertEqual restored.request.name "trial")
        (self.assertEqual (list restored.request.args) [candidate])
        (self.assertEqual (get (get (restored._continuation) 0) 0) fuel)
        (self.assertEqual (restored.resume 5) "rejected by stored decide")
        (self.assertEqual (.splitlines (.read-text ledger :encoding "utf-8")) [candidate]
          "Reopening and replying must not repeat the opening effect.")

        (setv new-review (proc.launch fresh-root [candidate active (.load reopened decide-id)])
              new-view (proc.observe new-review))
        (self.assertEqual (get new-view "status") "waiting" new-view)
        (proc.reply! new-review (get new-view "request" "id") 5)
        (self.assertEqual (proc.result new-review) "approved by stored decide"))

      (with [db (closing (open-store-db drift-path))]
        (setv drifted (Space db (review-caps ledger 2))
              same-reviewer (.commit drifted reviewer-source)
              other-decide (.commit drifted other-decide-source)
              fresh-root (compile-prog (read-prog source) data))
        (self.assertEqual same-reviewer.id reviewer-id)
        (self.assertNotEqual other-decide.id decide-id)
        (with [_ (self.assertRaises #(ValueError LookupError))]
          (thaw (json.loads serialized) fresh-root :resolve-revision drifted.load))

        (defn resolve-substituted [ident]
          (if (= ident decide-id) other-decide (.load drifted ident)))

        (with [_ (self.assertRaises #(ValueError LookupError))]
          (thaw (json.loads serialized) fresh-root :resolve-revision resolve-substituted)))
      (self.assertEqual (.splitlines (.read-text ledger :encoding "utf-8")) [candidate]))))