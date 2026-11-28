(require coder [defagent])
(require turn_forms [defturn])
(import hashlib hy json time)
(import contextlib [closing])
(import tempfile [NamedTemporaryFile])
(import pathlib [Path])
(import agent_forms [source-of])
(import activity [Journal disposition model-call])
(import inference [meter standard])
(import mail_store [open-mail prepare-turn! read-since send! subscribe! turn-notices])
(import project_forms [read-response])
(import turn_forms [check-reply turn-field turn-form])
(import repo_files [read-file snapshot])

(setv coder-address "coder@progp.test" reviewer-address "reviewer@progp.test"
      board '(topic "patches@progp.test" review)
      policy (dict standard :cache_key "articoder-mail-review-v1"))

(defn deliver! [db turn form]
  (setv [_ to [_ body] #* thread] form)
  (send! db turn.name turn.actor to body (when thread (int (get thread 1)))))

(defturn request [artifact] coder-address
  "Post one focused question about the tested change to the review topic."
  `(send! ~board '(review-request ~artifact (text question)))
  deliver!)

(defturn reply [request-id] reviewer-address
  "Answer the topic notice privately. Use the patch and guidelines to give one specific sentence and a score."
  `(send! ~coder-address '(review (text sentence) (integer score 1 10)) :in-reply-to ~request-id)
  deliver!)

(defturn acknowledge [reply-id score] coder-address
  "Acknowledge the private review with one concrete takeaway."
  `(acknowledge ~reply-id ~score (text takeaway)))

(defn turn! [db turn evidence invoke]
  (setv name turn.name
        prompt (prepare-turn! db name turn.actor (fn [notices] (turn-form turn notices evidence))))
  (defn finished? []
    (get (.fetchone (.execute db "SELECT receipt IS NOT NULL FROM turns WHERE name=?" [name])) 0))
  (when (finished?) (return))
  (when (.startswith prompt "(turn ")
    (setv [frozen] (turn-field (hy.read prompt) 'reply-with))
    (when (!= frozen turn.pattern)
      (raise (ValueError "The pending turn has a different reply interface. Start a fresh review directory."))))
  (setv start (time.monotonic) reply (model-call invoke policy prompt turn.actor name))
  (when (in "error" reply) (raise (RuntimeError (get reply "error"))))
  (setv cost (meter reply policy))
  (when (and (is cost None) (not (.get reply "subscription")))
    (disposition invoke reply "rejected" "Missing inference usage or price.")
    (raise (RuntimeError "Missing inference usage or price.")))
  (setv receipt (| reply {"estimated_usd" cost "seconds" (- (time.monotonic) start)})
        decision "superseded")
  (try
    (setv form (read-response (get reply "source") :mail True))
    (with [db]
      (.execute db "BEGIN IMMEDIATE")
      ;; Another caller may have completed the same turn while the model was running.
      (when (not (finished?))
        (check-reply turn.pattern form)
        (when turn.handler (turn.handler db turn form))
        (.execute db "UPDATE turns SET receipt=? WHERE name=?" [(json.dumps receipt) name])
        (setv decision "committed")))
    (except [error ValueError] (disposition invoke reply "rejected" (str error)) (raise)))
  (disposition invoke reply decision)
  None)

(defagent review-exchange [db artifact evidence invoke]
  (with [db]
    (for [actor [coder-address reviewer-address "harness@progp.test"]]
      (.execute db "INSERT OR IGNORE INTO members VALUES (?,?)" [(source-of board) actor]))
    (subscribe! db reviewer-address board '(review-request _ _))
    (send! db "ci" "harness@progp.test" board '(status ci-passed)))

  (turn! db (request artifact) evidence invoke)
  (setv request-id (get (.fetchone (.execute db "SELECT id FROM messages WHERE event='request'")) 0))
  (turn! db (reply request-id) evidence invoke)
  (setv [reply-id body] (.fetchone (.execute db "SELECT id,body FROM messages WHERE event='reply'")))
  (turn! db (acknowledge reply-id (get (hy.read body) 2)) {} invoke))

(defn review-run [root previous out backend invoke]
  (setv report (json.loads (.read-text previous))
        patch (.read-bytes (/ previous.parent "change.patch"))
        digest (.hexdigest (hashlib.sha256 patch)))
  (when (or (!= (.get report "status") "passed") (in "error" report) (!= digest (.get report "patch_sha256")))
    (raise (ValueError "Mail review requires a passed milestone and its verified patch.")))
  (setv base (get report "base") commit (.get report "commit")
        artifact (hy.as-model (if commit `(revision ~commit) `(patch ~digest)))
        evidence {"base" base "artifact" (source-of artifact)
                  "milestone" (get report "milestone" "claim") "patch" (.decode patch)
                  "acceptance_cases" (get report "attempts" -1 "acceptance" "tests")
                  "regression_cases" (get report "attempts" -1 "regressions" "tests")})
  (when (in "GUIDELINES.md" (get report "documents"))
    (setv (get evidence "guidelines") (read-file {:snapshot (snapshot root base)} "GUIDELINES.md")))
  (.mkdir out :parents True :exist_ok True)
  (setv identity (json.dumps [base digest commit backend evidence] :sort_keys True))
  (with [db (closing (open-mail (/ out "mail.sqlite3") identity))]
    (review-exchange db artifact evidence (Journal invoke (/ out "activity.sqlite3") backend))
    (setv turns (lfor [name actor prompt receipt] (.execute db "SELECT name,actor,prompt,receipt FROM turns ORDER BY rowid")
                  {"stage" name "actor" actor "input" prompt "notices" (turn-notices db name) "reply" (json.loads receipt)})
          transcript {"base" base "patch_sha256" digest "backend" backend "policy" policy "turns" turns
                      "board" (get (read-since db coder-address board 0) 0)}))
  (with [tmp (NamedTemporaryFile :mode "w" :dir out :delete False)]
    (json.dump transcript tmp :indent 2)
    (.write tmp "\n"))
  (.replace (Path tmp.name) (/ out "mail-review.json"))
  (for [turn turns]
    (print (get turn "actor") (get turn "stage"))
    (for [notice (get turn "notices")] (print "  in " notice))
    (print "  out" (get turn "reply" "source")))
  transcript)
