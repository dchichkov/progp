"Exact offline replay of synthetic provider fixtures."

(import hashlib json sqlite3)
(import contextlib [closing])
(import pathlib [Path])
(import audit [POLICY-FIELDS request-stage select-fields])

(setv REQUEST-POLICY-FIELDS
  (+ POLICY-FIELDS #("temperature" "top_p" "seed" "output_limit" "max_output_tokens" "instructions" "tools"
                    "tool_choice" "text" "service_tier" "reasoning" "prompt_cache_key" "store")))

(defn canonical-json [value]
  (json.dumps value :sort-keys True :allow-nan False :separators #("," ":")))

(defn digest [text]
  (.hexdigest (hashlib.sha256 (.encode text "utf-8" "surrogatepass"))))

(defn request-key [policy prompt]
  ;; Keep request contents out of the cassette.
  (setv stage (.get request-stage))
  (when (or (not stage) (not (.get policy "model")))
    (raise (ValueError "Cassette requests require a stage and model.")))
  (when (- (set policy) (set REQUEST-POLICY-FIELDS))
    (raise (ValueError "Unsupported cassette policy field.")))
  (digest (canonical-json [stage
                           (select-fields policy REQUEST-POLICY-FIELDS)
                           (digest prompt)])))

(defn fixture-reply [reply]
  ;; Accept only the synthetic fixture schema, never transport metadata.
  (when (not (and (is (type reply) dict)
               (= (set reply) #{"fixture" "source"})
               (is (get reply "fixture") True)
               (is (type (get reply "source")) str)))
    (raise (ValueError "Cassette replies must contain only fixture=True and string source.")))
  reply)

(defn lookup [db key]
  (.fetchone (.execute db "SELECT reply FROM request_fixtures WHERE request_key=?" [key])))

(defn open-cassette [path mode [source None]]
  "Return a two-argument provider that records or strictly replays fixtures."
  (setv path (.resolve (Path path)))
  (when (= mode "replay")
    (setv uri (+ (.as-uri path) "?mode=ro"))
    (defn replay [policy prompt]
      (setv key (request-key policy prompt))
      (when (not (.exists path))
        (raise (RuntimeError "Replay miss: cassette does not exist.")))
      (with [db (closing (sqlite3.connect uri :uri True :timeout 15))]
        (setv row (lookup db key)))
      (when (is row None)
        (raise (RuntimeError "Replay miss: no fixture matches this request.")))
      (fixture-reply (json.loads (get row 0))))
    (return replay))

  (when (!= mode "record")
    (raise (ValueError "Cassette mode must be record or replay.")))
  (when (not (callable source))
    (raise (TypeError "Record mode requires a fixture provider.")))
  (defn record [policy prompt]
    (setv key (request-key policy prompt)
          reply (fixture-reply (source policy prompt))
          encoded (canonical-json reply))
    (with [db (closing (sqlite3.connect path :timeout 15))]
      (with [db]
        ;; Serialize the lookup and insert so conflicting writers cannot replace a reply.
        (.execute db "BEGIN IMMEDIATE")
        (.execute db "CREATE TABLE IF NOT EXISTS request_fixtures (
                       request_key TEXT PRIMARY KEY NOT NULL, reply TEXT NOT NULL)")
        (setv row (lookup db key))
        (if (is row None)
            (.execute db "INSERT INTO request_fixtures(request_key,reply) VALUES(?,?)" [key encoded])
            (when (!= (get row 0) encoded)
              (raise (RuntimeError "Cassette conflict: this request already has a different fixture reply."))))))
    reply)
  record)
