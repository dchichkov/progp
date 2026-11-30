"The model activity journal. Each invocation owns its SQLite connection."
(import argparse json os sqlite3 tempfile time)
(import contextlib [closing])
(import contextvars [ContextVar])
(import run_budget [model-reservation time-limit])
(import datetime [datetime timezone])
(import pathlib [Path])
(import uuid [uuid4])

(setv _active-call (ContextVar "articoder_activity_call" :default None)
      POLICY-FIELDS #("model" "tier" "effort" "cache_key" "document_context" "experiment")
      REPLY-FIELDS #("source" "error" "model" "service_tier" "id" "usage" "subscription" "fixture"))

(defn now [] (.isoformat (datetime.now timezone.utc) :timespec "microseconds"))

(defn select-fields [record names]
  (dfor key names :if (in key record) key (get record key)))

(defn transport-event [kind #** fields]
  "Record the public protocol fields supplied by a transport adapter."
  (setv active (.get _active-call))
  (when (is-not active None)
    (setv [db call-id] active)
    (.execute db "INSERT INTO events(call_id,at,kind,data) VALUES(?,?,?,?)"
              [call-id (now) kind (json.dumps fields :ensure-ascii False)]))
  None)

(defn record-codex-event [event]
  (setv kind (.get event "type")
        fields (select-fields event ["thread_id" "usage"]))
  (when (in "item" event)
    (setv item (get event "item")
          public (select-fields item ["type" "id"]))
    (when (= (.get item "type") "agent_message")
      (setv (get public "text") (.get item "text")))
    (setv (get fields "item") public))
  (when (in kind ["error" "turn.failed"])
    (setv (get fields "message") (or (.get event "message") (.get (or (.get event "error") {}) "message"))))
  (transport-event (+ "codex." (str kind)) #** fields))

(defn record-api-request [payload]
  ;; The call row already holds the prompt. Only these settings belong in the event.
  (transport-event "api.request" #** (select-fields payload
    ["instructions" "tools" "tool_choice" "text" "model" "service_tier" "reasoning"
     "prompt_cache_key" "store" "max_output_tokens"])))

(defn record-api-item [item]
  (transport-event "api.item" :type (.get item "type") :id (.get item "id"))
  (when (= (.get item "type") "message")
    (for [part (.get item "content" [])]
      (setv kind (.get part "type"))
      (when (in kind ["output_text" "refusal"])
        (transport-event "api.message" :type kind :text (.get part (if (= kind "output_text") "text" "refusal")))))))

(defclass Journal []
  (defn __init__ [self invoke path backend]
    (setv self.invoke invoke  self.path (.resolve (Path path))  self.backend backend)
    ;; The database also contains the inputs to private turns.
    (os.close (os.open self.path (| os.O_CREAT os.O_WRONLY) 0o600))
    (with [db (closing (.connect self))]
      (.executescript db "
        CREATE TABLE IF NOT EXISTS calls (
          id TEXT PRIMARY KEY, started_at TEXT NOT NULL, finished_at TEXT, seconds REAL,
          backend TEXT NOT NULL, actor TEXT, stage TEXT, policy TEXT NOT NULL, input TEXT NOT NULL,
          status TEXT NOT NULL, response TEXT, error TEXT, decision TEXT, detail TEXT);
        CREATE TABLE IF NOT EXISTS events (
          seq INTEGER PRIMARY KEY, call_id TEXT NOT NULL REFERENCES calls(id),
          at TEXT NOT NULL, kind TEXT NOT NULL, data TEXT NOT NULL);
        CREATE INDEX IF NOT EXISTS events_by_call ON events(call_id,seq);"))
    None)

  (defn connect [self]
    (sqlite3.connect self.path :timeout 15 :isolation-level None))

  (defn __call__ [self policy prompt * [actor None] [stage None]]
    (setv call-id (. (uuid4) hex) start (time.monotonic))
    (with [db (closing (.connect self))]
      (.execute db "INSERT INTO calls(id,started_at,backend,actor,stage,policy,input,status)
                    VALUES(?,?,?,?,?,?,?,'started')"
                [call-id (now) self.backend actor stage (json.dumps (select-fields policy POLICY-FIELDS)) prompt])
      (setv token (.set _active-call #(db call-id)))
      (try
        (when (in "_context" policy)
          (import coder_context)
          (setv [view info] (get policy "_context"))
          (with [db] (coder_context.prepare db call-id view info)))
        (setv reply (self.invoke (dfor [k v] (.items policy) :if (!= k "_context") k v) prompt)
              status (if (in "error" reply) "failed" "returned")
              response (json.dumps (select-fields reply REPLY-FIELDS) :ensure-ascii False))
        (.execute db "UPDATE calls SET finished_at=?,seconds=?,status=?,response=?,error=? WHERE id=?"
                  [(now) (- (time.monotonic) start) status response (.get reply "error") call-id])
        {#** reply "activity_id" call-id}
        (except [exc BaseException]
          (setv status (if (isinstance exc Exception) "failed" "interrupted"))
          (.execute db "UPDATE calls SET finished_at=?,seconds=?,status=?,error=? WHERE id=?"
                    [(now) (- (time.monotonic) start) status f"{(. (type exc) __name__)}: {exc}" call-id])
          (setv exc.activity-id call-id)
          (raise))
        (finally (.reset _active-call token))))))

(setv request-stage (ContextVar "articoder_request_stage" :default None))

(defn model-call [invoke policy prompt actor stage]
  (setv token (.set request-stage stage))
  (try
    (time-limit)
    (with [usage (model-reservation invoke policy prompt stage)]
      (setv reply (if (isinstance invoke Journal)
                    (invoke policy prompt :actor actor :stage stage)
                    (invoke policy prompt)))
      (.update usage (or (.get reply "usage") {}))
      reply)
    (finally (.reset request-stage token))))

(defn disposition [invoke reply decision [detail None]]
  (when (and (isinstance invoke Journal) (in "activity_id" reply))
    (with [db (closing (.connect invoke))]
      (.execute db "UPDATE calls SET decision=?,detail=? WHERE id=?"
                [decision detail (get reply "activity_id")])))
  None)

(defn demo-journal [invoke backend name]
  (setv root (Path ".articoder-runs"))
  (.mkdir root :exist-ok True)
  (setv directory (Path (tempfile.mkdtemp :prefix (+ name "-") :dir root))
        journal (Journal invoke (/ directory "activity.sqlite3") backend))
  (print f"Model activity: {journal.path}" :flush True)
  journal)

(defn open-history [path]
  (setv db (sqlite3.connect (+ (.as-uri (.resolve (Path path))) "?mode=ro") :uri True)
        db.row-factory sqlite3.Row)
  db)

(defn recent-project-activity [invoke [actor "project-coder"]]
  "Return the planner's filtered receipt from its current journal."
  (when (not (isinstance invoke Journal)) (return []))
  (with [db (closing (open-history invoke.path))]
    (setv rows (.fetchall (.execute db "SELECT id,stage,status,decision
      FROM calls WHERE actor=? ORDER BY rowid DESC LIMIT 8" [actor])))
    (lfor row (reversed rows) (dict row))))

(defn matching-project-activity [invoke actor stage status decision]
  "Read matching receipts for one actor without loading prompts or replies."
  (when (not (isinstance invoke Journal)) (return []))
  (with [db (closing (open-history invoke.path))]
    (lfor row (.execute db "SELECT id,stage,status,decision FROM calls
      WHERE actor=? AND stage=? AND status=? AND decision=? ORDER BY rowid"
      [actor stage status decision])
      (dict row))))

(defn list-calls [path]
  "Return recorded call IDs in insertion order without reading call payloads."
  (with [db (closing (open-history path))]
    (lfor row (.execute db "SELECT id FROM calls ORDER BY rowid") (get row 0))))

(defn inspect-call [path call-id]
  "Read a recorded attempt and its ordered protocol events, or return None for an unknown ID."
  (with [db (closing (open-history path))]
    (setv row (.fetchone (.execute db "SELECT * FROM calls WHERE id=?" [call-id])))
    (when (is row None) (return None))
    (setv item (dict row))
    (for [key ["policy" "response"] :if (is-not (get item key) None)]
      (setv (get item key) (json.loads (get item key))))
    (setv (get item "events")
          (lfor [at kind data] (.execute db "SELECT at,kind,data FROM events WHERE call_id=? ORDER BY seq" [call-id])
                {"at" at "kind" kind "data" (json.loads data)}))
    item))

(import contextlib [contextmanager])

(setv project-check-recorder (ContextVar "project_check_recorder" :default None))

(defn [contextmanager] observe-project-check [record]
  (setv token (.set project-check-recorder record))
  (try (yield) (finally (.reset project-check-recorder token))))

(defn prepare-project-checks [db]
  "Create or migrate CI receipts inside the caller's write transaction."
  (.execute db "CREATE TABLE IF NOT EXISTS project_checks(
    id INTEGER PRIMARY KEY, started_at TEXT NOT NULL, stage TEXT NOT NULL,
    module_count INTEGER, seconds REAL, outcome TEXT, baseline_comparison_id TEXT,
    queue_wait_seconds REAL, sandbox_active_seconds REAL)")
  (setv columns (set (gfor row (.execute db "PRAGMA table_info(project_checks)") (get row 1))))
  (for [[name kind] [["module_count" "INTEGER"] ["seconds" "REAL"] ["outcome" "TEXT"]
                     ["baseline_comparison_id" "TEXT"] ["queue_wait_seconds" "REAL"]
                     ["sandbox_active_seconds" "REAL"]]
        :if (not (in name columns))]
    (.execute db f"ALTER TABLE project_checks ADD COLUMN {name} {kind}")))

(defn [contextmanager] project-check-session [path stage]
  "Record check-project calls in an existing activity journal under a host-supplied stage label."
  (setv uri (+ (.as-uri (.resolve (Path path))) "?mode=rw")
        errors [])
  (defn record [started-at module-count seconds outcome queue active]
    (try
      (with [db (closing (sqlite3.connect uri :uri True :timeout 15))]
        (with [db]
          (.execute db "BEGIN IMMEDIATE")
          (prepare-project-checks db)
          (.execute db "INSERT INTO project_checks
            (started_at,stage,module_count,seconds,outcome,queue_wait_seconds,sandbox_active_seconds)
            VALUES (?,?,?,?,?,?,?)" [started-at stage module-count seconds outcome queue active])))
      (except [err sqlite3.Error] (.append errors err))))
  (with [_ (observe-project-check record)]
    (try (yield)
         (except [err BaseException]
           (when errors (.add-note err "Failed to record project CI timing."))
           (raise))))
  (when errors (raise (RuntimeError "Failed to record project CI timing.") :from (get errors 0))))

(setv _measurement-session (ContextVar "baseline_measurement_session" :default None))

(defn [contextmanager] baseline-measurement-session [path]
  "Accumulate baseline timings in a host-owned database separate from job journals."
  (setv path (.resolve (Path path)))
  (os.close (os.open path (| os.O_CREAT os.O_WRONLY) 0o600))
  (with [db (closing (sqlite3.connect path :timeout 15))]
    (when (.fetchone (.execute db "SELECT 1 FROM sqlite_master WHERE name='calls'"))
      (raise (ValueError "Use a separate database for baseline measurements.")))
    (.execute db "CREATE TABLE IF NOT EXISTS baseline_measurements(
      comparison_id TEXT PRIMARY KEY, check_count INTEGER NOT NULL, cumulative_seconds REAL NOT NULL)"))
  (setv session {"path" path}
        token (.set _measurement-session session))
  (try
    (yield)
    (except [err BaseException]
      (when (in "error" session)
        (BaseException.add-note err "Failed to record a baseline measurement."))
      (raise))
    (else
      (when (in "error" session)
        (raise (RuntimeError "Failed to record a baseline measurement.") :from (get session "error"))))
    (finally (.reset _measurement-session token))))

(defn baseline-comparison-id [db signature]
  "Key comparison IDs to this journal without storing the host inputs."
  (import hmac)
  (.execute db "CREATE TABLE IF NOT EXISTS baseline_comparison_session(
    slot INTEGER PRIMARY KEY CHECK(slot=1), secret BLOB NOT NULL)")
  (.execute db "INSERT OR IGNORE INTO baseline_comparison_session(slot,secret) VALUES(1,?)"
            [(os.urandom 32)])
  (setv [secret] (.fetchone (.execute db "SELECT secret FROM baseline_comparison_session WHERE slot=1")))
  (.hexdigest (hmac.new secret (.encode (json.dumps signature)) "sha256")))

(defn record-baseline-measurement [signature seconds]
  (setv session (.get _measurement-session))
  (when (is-not session None)
    (try
      (with [db (closing (sqlite3.connect (get session "path") :timeout 15))]
        (with [db]
          (.execute db "INSERT INTO baseline_measurements(comparison_id,check_count,cumulative_seconds)
                        VALUES (?,1,?) ON CONFLICT(comparison_id) DO UPDATE SET
                        check_count=check_count+1, cumulative_seconds=cumulative_seconds+excluded.cumulative_seconds"
                    [(baseline-comparison-id db signature) seconds])))
      (except [err Exception]
        (setv (get session "error") err)))))

(defn timing-profile [path * [include-cache-usage False] [include-baseline-comparisons False] [include-ci-timing False]]
  "Read model and CI timings, with optional cache coverage and baseline comparisons."
  (with [db (closing (open-history path))]
    (setv calls []
          cache-by-stage {}
          cache-usage {"cached_input_tokens" 0 "uncached_input_tokens" 0
                       "calls_with_cache_usage" 0})
    (setv measurement-db (.fetchone (.execute db "SELECT 1 FROM sqlite_master WHERE type='table' AND name='baseline_measurements'")))
    (for [row (if measurement-db [] (.execute db "SELECT id,started_at,actor,stage,status,seconds AS elapsed_seconds,response
                            FROM calls ORDER BY rowid"))]
      (setv call (dict row)
            reply (json.loads (or (.pop call "response") "{}"))
            source (.get reply "source")
            usage (or (.get reply "usage") {})
            (get call "reply_bytes") (if (isinstance source str) (len (.encode source "utf-8")) None)
            (get call "output_tokens") (.get usage "output_tokens"))
      (when include-cache-usage
        (setv coverage (.setdefault cache-by-stage (get call "stage")
                                    {"total_calls" 0 "calls_without_cache_usage" 0})
              input-tokens (.get usage "input_tokens")
              cached (.get usage "cached_input_tokens"))
        (+= (get coverage "total_calls") 1)
        (when (is cached None)
          (setv details (.get usage "input_tokens_details"))
          (when (isinstance details dict)
            (setv cached (.get details "cached_tokens"))))
        (if (and (is (type input-tokens) int) (is (type cached) int)
                 (<= 0 cached input-tokens))
            (do
              (+= (get cache-usage "cached_input_tokens") cached)
              (+= (get cache-usage "uncached_input_tokens") (- input-tokens cached))
              (+= (get cache-usage "calls_with_cache_usage") 1))
            (+= (get coverage "calls_without_cache_usage") 1)))
      (.append calls call))
    ;; Read CI attempts and aggregates from the same snapshot during concurrent checks.
    (.execute db "BEGIN")
    (setv columns (set (gfor row (.execute db "PRAGMA table_info(project_checks)") (get row 1)))
          fields (if (in "seconds" columns) "module_count,seconds AS elapsed_seconds,outcome"
                    "NULL AS module_count,NULL AS elapsed_seconds,NULL AS outcome"))
    (when include-ci-timing
      (for [name ["queue_wait_seconds" "sandbox_active_seconds"]]
        (+= fields (+ "," (if (in name columns) name (+ "NULL AS " name))))))
    (setv checks (if columns
      (lfor row (.execute db f"SELECT rowid AS id,started_at,stage,{fields} FROM project_checks ORDER BY rowid") (dict row))
      []))
    (setv report {"calls" calls "checks" checks})
    (when include-baseline-comparisons
      (setv (get report "baseline_comparisons")
        (cond measurement-db
          (lfor row (.execute db "SELECT comparison_id,check_count,cumulative_seconds FROM baseline_measurements ORDER BY rowid") (dict row))
          (in "baseline_comparison_id" columns)
          (lfor row (.execute db "SELECT baseline_comparison_id AS comparison_id,
                      COUNT(*) AS check_count, SUM(seconds) AS cumulative_seconds
                    FROM project_checks
                    WHERE stage='baseline-ci' AND outcome='pass'
                      AND baseline_comparison_id IS NOT NULL AND seconds IS NOT NULL
                    GROUP BY baseline_comparison_id ORDER BY MIN(rowid)")
            (dict row))
          True [])))
    (when include-cache-usage
      (setv (get cache-usage "total_calls") (len calls)
            (get report "cache_usage") cache-usage
            (get report "cache_usage_by_stage") cache-by-stage))
    report))

(defn main []
  (setv cli (argparse.ArgumentParser :description "Inspect recorded Articoder model traffic."))
  (.add-argument cli "database" :type Path)
  (.add-argument cli "--id" :help "show the complete input, response and protocol events for this call")
  (.add-argument cli "--context" :action "store_true" :help "profile coder context by stage, or by field with --id")
  (.add-argument cli "--timing" :action "store_true" :help "show model and CI elapsed time, including initial CI queue wait and sandbox activity when measured")
  (setv args (.parse-args cli))
  (when args.timing
    (print (json.dumps (timing-profile args.database :include-cache-usage True :include-baseline-comparisons True :include-ci-timing True) :indent 2))
    (return))
  (when args.context
    (import coder_context :as ctx)
    (with [db (closing (open-history args.database))]
      (try (print (json.dumps (if args.id (ctx.call-profile db args.id) (ctx.run-profile db)) :indent 2))
           (except [error ValueError] (.exit cli 1 (+ (str error) "\n")))))
    (return))
  (if args.id
      (let [item (inspect-call args.database args.id)]
        (when (is item None) (.exit cli 1 "Unknown call ID.\n"))
        (print (json.dumps item :ensure-ascii False :indent 2)))
      (with [db (closing (open-history args.database))]
        (print "CALL ID  UTC START  BACKEND  ACTOR  STAGE  STATUS  DECISION  INPUT TOKENS  OUTPUT TOKENS  CACHED INPUT")
        (for [row (.execute db "SELECT id,started_at,backend,actor,stage,status,decision,
                  json_extract(response,'$.usage.input_tokens'), json_extract(response,'$.usage.output_tokens'),
                  coalesce(json_extract(response,'$.usage.cached_input_tokens'),
                           json_extract(response,'$.usage.input_tokens_details.cached_tokens'))
                  FROM calls ORDER BY rowid")]
          (print (.join "  " (gfor value row (if (is value None) "-" (str value)))))))))

(when (= __name__ "__main__") (main))
