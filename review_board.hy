"Shared project review topic and its Desktop view."
(import hy os sqlite3 subprocess)
(import contextlib [closing contextmanager])
(import abstract.mail [matches?])
(import pathlib [Path])
(import agent_forms [source-of])
(import mail_store [fields member? notice publish-topic! record-signal! signal-event signal-tally subscribe! subscription-snapshot])

(setv board '(topic "patches@progp.test" review)
      desktop-reader "articoder@progp.test")

(defn board-file [root backend [create True]]
  (when (not (and backend (= (. (Path backend) name) backend) (not (.startswith backend "."))))
    (raise (ValueError "Unknown project board backend.")))
  (setv common (os.fsdecode (.rstrip (subprocess.check-output
          ["git" "-C" (str root) "rev-parse" "--path-format=absolute" "--git-common-dir"]) b"\n"))
        directory (/ (Path common) "articoder-boards"))
  (when create (.mkdir directory :mode 0o700 :exist-ok True))
  (/ directory (+ backend ".sqlite3")))

(defn board-identity [backend] (+ "articoder-review-board-v1/" backend))

(defn desktop-notice [row]
  (hy.read (notice row :excerpt True)))

(defn post-counts [db post]
  ;; The full (tally post) also names the volunteers. Feed space is for posts.
  (cut (signal-tally db board post) 0 -2))

(defn board-identity? [db backend]
  (= (.fetchone (.execute db "SELECT identity FROM run WHERE singleton=1"))
     #((board-identity backend))))

(defn shared-board? [root backend path]
  "Only a local opt-in naming this Git common directory enables shared reads."
  (try
    (setv upstream (Path (os.fsdecode (.rstrip (subprocess.check-output
      ["git" "-C" (str root) "config" "--local" "--get" "articoder.reviewBoardUpstream"]) b"\n"))))
    (and (.is-absolute upstream)
         (= (.resolve (. (board-file upstream backend :create False) parent parent))
            (.resolve (. path parent parent))))
    (except [[ValueError OSError RuntimeError subprocess.SubprocessError]] False)))

(defn board-subscription-snapshot [root backend actor * [main-only False]]
  "Default the main-topic subscription and read bounded public evidence."
  (try
    (setv path (board-file root backend :create False) route (source-of board))
    (when (not (.is-file path)) (return []))
    ;; Open a writer only if a default is missing. If the write fails,
    ;; recheck access and read the existing subscriptions in a fresh transaction.
    (for [[mode ensure-default] [["ro" True] ["rw" True] ["ro" False]]]
      (try
        (with [db (closing (sqlite3.connect (+ (.as-uri path) "?mode=" mode) :uri True :timeout 1))
               _ db]
          (when (= mode "rw") (.execute db "PRAGMA foreign_keys=ON"))
          (.execute db (if (= mode "ro") "BEGIN" "BEGIN IMMEDIATE"))
          (when (not (board-identity? db backend)) (return []))
          (setv reader (cond (member? db actor route) actor
                             (and (not main-only) (member? db desktop-reader route)
                                  (shared-board? root backend path)) desktop-reader))
          (when (and ensure-default (is-not reader None)
                     (not (.fetchone (.execute db "SELECT 1 FROM subscriptions WHERE topic=? AND actor=? LIMIT 1"
                                                [route reader]))))
            (when (= mode "ro") (continue))
            (subscribe! db reader board '_))
          (defn public-notice [row]
            (setv form (desktop-notice row))
            (when (= (get row 2) route)
              (setv form `(~@(cut form 0 -2) :tally ~(post-counts db (get row 0)) ~@(cut form -2 None))))
            (source-of form))
          (return (subscription-snapshot db actor :render public-notice :topic (when main-only route)
                    :shared (when (and (is-not reader None) (!= reader actor)) #(reader route)))))
        (except [sqlite3.Error]
          (when (= mode "ro") (raise)))))
    (except [[ValueError OSError subprocess.SubprocessError sqlite3.Error]] [])))

(defn board-reply-context [root backend actor [parent-id None]]
  "Return the requested public notice (latest by default) and an authorized reply writer."
  (when (and (is-not parent-id None)
             (not (and (isinstance parent-id int) (not (isinstance parent-id bool))
                       (<= -9223372036854775808 parent-id 9223372036854775807))))
    (return None))
  (setv route (source-of board))
  (try
    (setv path (board-file root backend :create False))
    (when (not (.is-file path)) (return None))
    (setv uri (.as-uri path))
    (with [db (closing (sqlite3.connect (+ uri "?mode=ro") :uri True :timeout 1))]
      (.execute db "BEGIN")
      (when (not (and (board-identity? db backend) (member? db actor route)))
        (return None))
      (setv query f"SELECT {fields} FROM messages m WHERE m.destination=?"
            row (.fetchone (if (is parent-id None)
              (.execute db (+ query " ORDER BY m.id DESC LIMIT 1") [route])
              (.execute db (+ query " AND m.id=?") [route parent-id])))))
    (except [[ValueError OSError subprocess.SubprocessError sqlite3.Error]] (return None)))
  (when (is row None) (return None))
  (defn publish [event body parent]
    (with [db (closing (sqlite3.connect (+ uri "?mode=rw") :uri True :timeout 1))]
      (.execute db "PRAGMA foreign_keys=ON")
      (defn authorize []
        (when (not (and (board-identity? db backend) (member? db actor route)))
          (raise (ValueError "Sender is outside the authorized review topic."))))
      (publish-topic! db authorize event actor board body parent)))
  #((desktop-notice row) publish))

(defn _unavailable-post []
  (ValueError "No accessible post on the project's review topic."))

(defn [contextmanager] _reaction-board [root backend mode]
  (setv path (try (board-file root backend :create False)
                  (except [[ValueError OSError subprocess.SubprocessError]]
                    (raise (_unavailable-post) :from None))))
  (try
    (with [db (closing (sqlite3.connect (+ (.as-uri path) "?mode=" mode) :uri True
                                        :timeout (if (= mode "rw") 15 1)))]
      (yield #(db path)))
    (except [err sqlite3.Error]
      (when (in (getattr err "sqlite_errorcode" None) [sqlite3.SQLITE_BUSY sqlite3.SQLITE_LOCKED])
        (raise (ValueError "The review board is busy. Retry this action.") :from err))
      (raise (_unavailable-post) :from None))))

(defn _require-reaction-access [db root backend path actor parent]
  (when (not (and (isinstance parent int) (not (isinstance parent bool))
                  (<= 1 parent 9223372036854775807) (board-identity? db backend)))
    (raise (_unavailable-post)))
  (setv route (source-of board)
        row (.fetchone (.execute db "SELECT body FROM messages WHERE destination=? AND id=?"
                                  [route parent])))
  (when (is row None) (raise (_unavailable-post)))
  (when (member? db actor route) (return))
  (when (and (member? db desktop-reader route) (shared-board? root backend path))
    (setv body (hy.read (get row 0)))
    (when (any (gfor [pattern] (.execute db "SELECT pattern FROM subscriptions WHERE topic=? AND actor=?"
                                         [route desktop-reader])
                     (matches? (hy.read pattern) body)))
      (return)))
  (raise (_unavailable-post)))

(defn board-tally [root backend actor parent [event None]]
  "Read the tally for a currently visible main-board post."
  (with [connection (_reaction-board root backend "ro")]
    (setv [db path] connection)
    (.execute db "BEGIN")
    (_require-reaction-access db root backend path actor parent)
    (when (signal-event db event)
      (raise (ValueError "This action slot already committed a signal.")))
    (signal-tally db board parent)))

(defn board-signal! [root backend actor parent mark event]
  "Record the host-bound actor's signal and return its tally atomically."
  (with [connection (_reaction-board root backend "rw")]
    (setv [db path] connection)
    (with [db]
      (.execute db "PRAGMA foreign_keys=ON")
      ;; Keep the write transaction open through the tally, beyond the signal savepoint.
      (.execute db "BEGIN IMMEDIATE")
      (setv position (record-signal! db (fn [] (_require-reaction-access db root backend path actor parent))
                                     event actor board parent mark))
      (signal-tally db board parent :through position))))

(defn board-signal-receipt [root backend actor event]
  "Recover this actor's committed slot. A hidden post reserves its slot without revealing its contents."
  (with [connection (_reaction-board root backend "ro")]
    (setv [db path] connection)
    (.execute db "BEGIN")
    (when (not (board-identity? db backend)) (return None))
    (setv row (signal-event db event))
    (when row
      (setv [position route parent author mark] row)
      (when (and (= route (source-of board)) (= author actor))
        (try (_require-reaction-access db root backend path actor parent)
             (except [ValueError] (return {"event" event})))
        {"event" event "actor" actor "action" (source-of `(signal! ~parent ~mark))
         "tally" (source-of (signal-tally db board parent :through position))}))))

(defn board-page [root backend actor topic [after None] [needle None] [parent-id None]]
  ;; The host supplies the actor. This view only decodes public posts on the review topic.
  (when (or (!= actor desktop-reader) (!= topic board))
    (raise (ValueError "Desktop can read the project's review topic.")))
  (when (and (is-not after None) (not (and (is (type after) int) (<= 0 after 9223372036854775807))))
    (raise (ValueError "Use a nonnegative message ID as the board cursor.")))
  (when (and (is-not parent-id None)
             (not (and (isinstance parent-id int) (not (isinstance parent-id bool))
                       (<= -9223372036854775808 parent-id 9223372036854775807))))
    (raise (ValueError "Use a valid message ID as the board parent.")))
  (setv path (board-file root backend :create False)
        rows []
        tallies []
        page-size 5
        thread-page (and (is-not after None) (is-not parent-id None)))
  (if (not (.is-file path))
    (when (is-not parent-id None) (raise (ValueError "No such public parent on this topic.")))
    (with [db (closing (sqlite3.connect (+ (.as-uri path) "?mode=ro") :uri True))]
      (.execute db "BEGIN")
      (when (not (board-identity? db backend))
        (raise (ValueError "The mailbox belongs to another board or backend.")))
      (setv route (source-of topic))
      (when (not (member? db actor route))
        (raise (ValueError f"Board membership required for {actor}. The project host can grant --review-member {actor}.")))
      (when (and (is-not parent-id None)
                 (not (.fetchone (.execute db "SELECT 1 FROM messages WHERE destination=? AND id=?"
                                          [route parent-id]))))
        (raise (ValueError "No such public parent on this topic.")))
      (setv params [route]
            query (+ f"SELECT {fields} FROM messages m WHERE m.destination=?"
                     (if (is parent-id None) "" " AND m.parent=?")
                     (if (is after None) "" " AND m.id>?")
                     (if (is needle None) "" " AND instr(m.body, ?) > 0")
                     (if (is after None) " ORDER BY m.id DESC" " ORDER BY m.id")
                     f" LIMIT {(if thread-page (+ page-size 1) page-size)}"))
      (when (is-not parent-id None) (.append params parent-id))
      (when (is-not after None) (.append params after))
      (when (is-not needle None) (.append params needle))
      (setv rows (.fetchall (.execute db query params)))
      (when (is after None) (.reverse rows))
      (setv tallies (lfor row (cut rows 0 page-size) (post-counts db (get row 0))))))
  (setv has-more (> (len rows) page-size))
  (when has-more (setv rows (cut rows 0 page-size)))
  (hy.as-model `(board ~board (notices ~@(map desktop-notice rows))
                       (cursor ~(if rows (get rows -1 0) (or after 0)))
                       ~@(if thread-page [`(has-more ~has-more)] [])
                       (tallies ~@tallies))))
