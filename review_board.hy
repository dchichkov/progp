"Shared project review topic and its Desktop view."
(import hy os sqlite3 subprocess)
(import contextlib [closing])
(import pathlib [Path])
(import agent_forms [source-of])
(import mail_store [fields member? notice])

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
  (setv [ident sender destination body parent] row)
  (if (<= (len (.encode body)) 900)
    (hy.read (notice row))
    `(notice ~ident :from ~sender :to ~board :in-reply-to ~parent
       :body-excerpt ~(.decode (cut (.encode body) 0 800) "utf-8" "ignore"))))

(defn board-page [root backend actor topic [after None] [needle None]]
  ;; The host supplies the actor. This view only decodes public posts on the review topic.
  (when (or (!= actor desktop-reader) (!= topic board))
    (raise (ValueError "Desktop can read the project's review topic.")))
  (when (and (is-not after None) (not (and (is (type after) int) (<= 0 after 9223372036854775807))))
    (raise (ValueError "Use a nonnegative message ID as the board cursor.")))
  (setv path (board-file root backend :create False) rows [])
  (when (.is-file path)
    (with [db (closing (sqlite3.connect (+ (.as-uri path) "?mode=ro") :uri True))]
      (.execute db "BEGIN")
      (when (!= (.fetchone (.execute db "SELECT identity FROM run WHERE singleton=1")) #((board-identity backend)))
        (raise (ValueError "The mailbox belongs to another board or backend.")))
      (setv route (source-of topic))
      (when (not (member? db actor route))
        (raise (ValueError f"Board membership required for {actor}. The project host can grant --review-member {actor}.")))
      (setv params [route]
            query (+ f"SELECT {fields} FROM messages m WHERE m.destination=?"
                     (if (is after None) "" " AND m.id>?")
                     (if (is needle None) "" " AND instr(m.body, ?) > 0")
                     (if (is after None) " ORDER BY m.id DESC" " ORDER BY m.id")
                     " LIMIT 5"))
      (when (is-not after None) (.append params after))
      (when (is-not needle None) (.append params needle))
      (setv rows (.fetchall (.execute db query params)))
      (when (is after None) (.reverse rows))))
  (hy.as-model `(board ~board (notices ~@(map desktop-notice rows))
                       (cursor ~(if rows (get rows -1 0) (or after 0))))))
