(require coder [defagent])
(require turn_forms [defturn])
(import hashlib hy json subprocess time)
(import contextlib [closing])
(import tempfile [NamedTemporaryFile])
(import pathlib [Path])
(import functools [partial])
(import agent_forms [source-of])
(import audit [Journal disposition model-call])
(import inference [meter standard])
(import mail_store [member? notice open-mail prepare-turn! read-since send! subscribe! turn-notices])
(import owners [owner-address read-owners review-routes])
(import project_forms [read-response])
(import turn_forms [check-reply turn-field turn-form])
(import repo_files [changed-paths read-file snapshot])

(setv coder-address "coder@progp.test" reviewer-address "reviewer@progp.test"
      board '(topic "patches@progp.test" review)
      host-members [coder-address reviewer-address "harness@progp.test" "mail@progp.test" "runtime@progp.test"]
      policy (dict standard :cache_key "articoder-mail-review-v1"))

(defn deliver! [db turn form * [notify #()]]
  (setv [_ to [_ body] #* thread] form)
  (send! db turn.name turn.actor to body (when thread (int (get thread 1))) :notify notify))

(defturn request [artifact] coder-address
  "Post one focused question about the tested change to the review topic."
  `(send! ~board '(review-request ~artifact (text question)))
  deliver!)

(defturn reply [request-id [actor reviewer-address]] actor
  "Answer the topic notice privately. Use the patch and guidelines to give one specific sentence and a score."
  `(send! ~coder-address '(review (text sentence) (integer score 1 10)) :in-reply-to ~request-id)
  deliver!)

(defturn acknowledge [reply-id score] coder-address
  "Acknowledge the private review with one concrete takeaway."
  `(acknowledge ~reply-id ~score (text takeaway)))

(defn turn! [db turn evidence invoke [key None] [message-id None]]
  (setv name (or key turn.name)
        prompt (prepare-turn! db name turn.actor (fn [notices] (turn-form turn notices evidence)) message-id))
  (defn finished? []
    (get (.fetchone (.execute db "SELECT receipt IS NOT NULL FROM turns WHERE name=?" [name])) 0))
  (when (finished?) (return))
  (when (.startswith prompt "(turn ")
    (setv [frozen] (turn-field (hy.read prompt) 'reply-with))
    (when (!= frozen turn.pattern)
      (raise (ValueError "The pending turn has a different reply interface. Start a fresh review directory."))))
  (setv start (time.monotonic) reply (model-call invoke policy prompt turn.actor turn.name))
  (when (in "error" reply) (raise (RuntimeError (get reply "error"))))
  (setv cost (meter reply policy))
  (when (and (is cost None) (not (.get reply "subscription")))
    (disposition invoke reply "rejected" "Missing inference usage or price.")
    (raise (RuntimeError "Missing inference usage or price.")))
  (setv receipt (| reply {"estimated_usd" cost "seconds" (- (time.monotonic) start)})
        decision "superseded")
  (when (and key (!= key turn.name) (isinstance invoke Journal))
    (setv (get receipt "activity_database") (str invoke.path)))
  (try
    (setv form (read-response (get reply "source") :mail True))
    (with [db]
      (.execute db "BEGIN IMMEDIATE")
      ;; Another caller may have completed the same turn while the model was running.
      (when (not (finished?))
        (check-reply turn.pattern form)
        (when turn.handler (turn.handler db (turn._replace :name name) form))
        (.execute db "UPDATE turns SET receipt=? WHERE name=?" [(json.dumps receipt) name])
        (setv decision "committed")))
    (except [error ValueError] (disposition invoke reply "rejected" (str error)) (raise)))
  (disposition invoke reply decision)
  None)

(defagent review-exchange [db artifact evidence invoke [routes None] [scope ""] [members #()]]
  (setv owned? (is-not routes None)
        actors (if owned? (sorted routes) [reviewer-address]))
  (defn key [stage [actor None]]
    (if owned? (.join "/" (filter None [scope actor stage])) stage))
  (with [db]
    (for [actor (if owned? [#* host-members #* members] [coder-address reviewer-address "harness@progp.test"])]
      (.execute db "INSERT OR IGNORE INTO members VALUES (?,?)" [(source-of board) (owner-address actor)]))
    (if owned?
      (for [actor actors]
        (when (not (member? db actor (source-of board)))
          (raise (ValueError f"Review owner {actor} needs board membership (--review-member)."))))
      (do (subscribe! db reviewer-address board '(review-request _ _))
          (send! db "ci" "harness@progp.test" board '(status ci-passed)))))
  (setv post (request artifact) request-key (key "request"))
  (when owned? (setv post (post._replace :handler (partial deliver! :notify actors))))
  (turn! db post evidence invoke request-key (when owned? ':empty))
  (setv [request-id] (.fetchone (.execute db "SELECT id FROM messages WHERE event=?" [request-key])))
  (for [actor actors]
    (setv reply-key (key "reply" actor)
          facts (if owned? (| evidence {"owned_paths" (get routes actor)}) evidence))
    (turn! db (reply request-id actor) facts invoke reply-key (when owned? request-id))
    (setv [reply-id body] (.fetchone (.execute db "SELECT id,body FROM messages WHERE event=?" [reply-key])))
    (turn! db (acknowledge reply-id (get (hy.read body) 2)) {} invoke (key "acknowledge" actor)
           (when owned? reply-id)))
  request-id)

(defn board-file [root backend]
  ;; Linked worktrees share the same repo board, independent of run directories.
  (setv common (.decode (.rstrip (subprocess.check-output
          ["git" "-C" (str root) "rev-parse" "--path-format=absolute" "--git-common-dir"]) b"\n"))
        directory (/ (Path common) "articoder-boards"))
  (.mkdir directory :mode 0o700 :exist-ok True)
  (/ directory (+ backend ".sqlite3")))

(defn review-run [root previous out backend invoke [members #()]]
  (setv report (json.loads (.read-text previous))
        patch (.read-bytes (/ previous.parent "change.patch"))
        digest (.hexdigest (hashlib.sha256 patch)))
  (when (or (!= (.get report "status") "passed") (in "error" report) (!= digest (.get report "patch_sha256")))
    (raise (ValueError "Mail review requires a passed milestone and its verified patch.")))
  (setv base (get report "base") tree (snapshot root base) commit (.get report "commit")
        owned? (in "OWNERS.arti" (get tree :entries))
        artifact (hy.as-model (if commit `(revision ~commit) `(patch ~digest)))
        scope "" routes None
        evidence {"base" base "artifact" (source-of artifact)
                  "milestone" (get report "milestone" "claim") "patch" (.decode patch)
                  "acceptance_cases" (get report "attempts" -1 "acceptance" "tests")
                  "regression_cases" (get report "attempts" -1 "regressions" "tests")})
  (when (in "GUIDELINES.md" (get report "documents"))
    (setv (get evidence "guidelines") (read-file {:snapshot tree} "GUIDELINES.md")))
  (.mkdir out :parents True :exist-ok True)
  (setv identity (json.dumps [base digest commit backend evidence] :sort_keys True)
        path (/ out "mail.sqlite3"))
  (when owned?
    (when (or (!= base (get tree :commit)) (and commit (!= commit (get (snapshot root commit) :commit))))
      (raise (ValueError "Owner review requires full pinned commit IDs.")))
    (setv rules (read-owners (read-file {:snapshot tree} "OWNERS.arti"))
          paths (changed-paths root base patch commit)
          routes (review-routes rules paths)
          artifact (hy.as-model `(change (base ~base) ~artifact))
          (get evidence "artifact") (source-of artifact)
          (get evidence "changed_paths") paths
          scope (.join "/" [base digest (or commit "patch")])
          path (board-file root backend)
          identity (+ "articoder-review-board-v1/" backend)))
  (with [db (closing (open-mail path identity))]
    (setv request-id (review-exchange db artifact evidence (Journal invoke (/ out "activity.sqlite3") backend)
                                      routes scope members)
          prefix (if owned? (+ scope "/") "")
          turns (lfor [key actor prompt receipt] (.execute db
                   "SELECT name,actor,prompt,receipt FROM turns WHERE substr(name,1,?)=? ORDER BY rowid"
                   [(len prefix) prefix])
                  {"stage" (get (.rsplit key "/" 1) -1) "actor" actor "input" prompt
                   "notices" (turn-notices db key) "reply" (json.loads receipt)})
          public (if owned?
                   [(notice (.fetchone (.execute db
                     "SELECT id,sender,destination,body,parent FROM messages WHERE id=?" [request-id])))]
                   (get (read-since db coder-address board 0) 0))
          transcript {"base" base "patch_sha256" digest "backend" backend "policy" policy
                      "turns" turns "board" public})
    (when owned? (.update transcript {"owners" routes "mailbox" (str path) "request_id" request-id})))
  (with [tmp (NamedTemporaryFile :mode "w" :dir out :delete False)]
    (json.dump transcript tmp :indent 2)
    (.write tmp "\n"))
  (.replace (Path tmp.name) (/ out "mail-review.json"))
  (for [turn turns]
    (print (get turn "actor") (get turn "stage"))
    (for [incoming (get turn "notices")] (print "  in " incoming))
    (print "  out" (get turn "reply" "source")))
  transcript)
