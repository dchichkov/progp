(import hy json re unittest)
(import contextlib [closing])
(import identity [principal])
(import mail_store [open-mail read-since send! subscribe!])
(import review_board [board-identity])
(import test_project_mail_snapshot [deliver])
(import test_project_public_planning [backend plan-turn rfc rfc-claim])
(import test_project_topic_reply [fixture host other-topic strings worker])

(setv match-end "busy-board-required-final-argument-0df1"
      pattern `(rfc _ ~match-end)
      tail "busy-board-oversized-tail-60b8"
      overflow "busy-board-old-overflow-752a"
      nearby "busy-board-recent-short-rfc-c23c"
      unrelated "busy-board-unrelated-body-9b01"
      board-private "busy-board-direct-body-a1c5"
      late-public "busy-board-late-rfc-533a"
      fresh-private "busy-board-fresh-inbox-73fa")

(defn publish [db event text parent]
  (send! db event host other-topic `(rfc ~text ~match-end) parent))

(defn exercise [case values]
  (setv [folder root base path _ parent actor] values
        author (principal host backend)
        body (+ rfc " " (* "é" 25) (* "x" 4800) tail))
  (with [db (closing (open-mail path (board-identity backend)))]
    (with [db]
      (subscribe! db worker other-topic pattern)
      (for [i (range 16)]
        (publish db f"busy-history-{i}" (+ (if (< i 8) overflow "busy-recent-history") f"-{i}-" (* "m" 550)) parent))
      (publish db "busy-short" nearby parent)
      (setv ident (publish db "busy-oversized" body parent))
      (for [i (range 12)]
        (send! db f"busy-unrelated-{i}" host other-topic `(rfc ~unrelated "wrong final argument") parent)
        (send! db f"busy-direct-{i}" host worker `(rfc ~board-private ~match-end))))
    (setv history (repr (read-since db worker other-topic 0 pattern)))
    (.assertIn case tail history "The real subscription must match the original oversized body")
    (.assertIn case overflow history)
    (.assertNotIn case unrelated history))
  (defn arrive []
    (with [db (closing (open-mail path (board-identity backend)))]
      (with [db] (publish db "busy-late" late-public parent)))
    (deliver author actor fresh-private fresh-private))
  (setv [[first retry] acceptance] (plan-turn case folder root base actor "busy-plan" arrive))
  (.assertIn case "requested_excerpt" retry)
  (.assertIn case "Repair the fixture value from 1 to 2." retry)
  #(first retry acceptance ident parent))

(defn public-field [case request]
  ;; Recover the actual JSON field and its wire spelling, including escaping.
  (setv decoder (json.JSONDecoder))
  (for [brace (re.finditer r"\{" request)]
    (setv start (.start brace))
    (try
      (setv [obj end] (.raw-decode decoder request start))
      (except [json.JSONDecodeError] (continue)))
    (for [[key value] (.items obj)]
      (when (any (gfor text (strings value) (in rfc text)))
        (setv chunk (cut request start end)
              label (+ (re.escape (json.dumps key)) r"\s*:\s*"))
        (for [match (re.finditer label chunk)]
          (setv [decoded stop] (.raw-decode decoder chunk (.end match)))
          (when (= decoded value)
            (return #(value (cut chunk (.end match) stop))))))))
  (.fail case "The planning context did not carry the newest matching RFC"))

(defn read-notices [case value]
  (setv notices [])
  (for [text (strings value)
        start (re.finditer r"\(notice\s+" text)]
    (try
      (setv form (hy.read (cut text (.start start) None)))
      (except [error Exception] (.fail case f"Invalid Lisp notice: {error}")))
    (.assertTrue case (and (isinstance form hy.models.Expression) (>= (len form) 2)))
    (.append notices form))
  notices)

(defclass FixturePreflight [unittest.TestCase]
  (defn test_busy_board_and_planning_read_fixture [self]
    (with [values (fixture)]
      (exercise self values))))

(defclass PublicPlanningBudget [unittest.TestCase]
  (defn test_newest_matching_notice_is_excerpted_and_frozen_within_budget [self]
    (with [values (fixture)]
      (setv [first retry acceptance ident parent] (exercise self values)
            [value wire] (public-field self first)
            notices (read-notices self value)
            newest (next (gfor n notices :if (and (isinstance (get n 1) hy.models.Integer) (= (int (get n 1)) ident)) n) None))
      (.assertIsNotNone self newest "Newer unrelated and direct posts must not hide the matching RFC")
      (setv metadata (dict (zip (cut newest 2 None 2) (cut newest 3 None 2)))
            excerpt-key (hy.models.Keyword "body-excerpt"))
      (.assertIn self excerpt-key metadata "An oversized planning notice must use :body-excerpt, not its full body")
      (setv excerpt (get metadata excerpt-key))
      (.assertIsInstance self excerpt str)
      (.assertIn self rfc excerpt)
      (.assertTrue self (.startswith excerpt "(rfc "))
      (.assertLessEqual self (len (.encode excerpt "utf-8")) 800)
      (.assertNotIn self (hy.models.Keyword "body") metadata)
      (setv sender (get metadata (hy.models.Keyword "from")))
      (.assertIsInstance self sender hy.models.String)
      (.assertEqual self (str sender) host)
      (.assertEqual self (.get metadata (hy.models.Keyword "to")) other-topic)
      (setv linked (get metadata (hy.models.Keyword "in-reply-to")))
      (.assertIsInstance self linked hy.models.Integer)
      (.assertEqual self (int linked) parent)
      (.assertIn self nearby wire)
      (.assertLessEqual self (len notices) 8)
      (.assertLessEqual self (len (.encode wire "utf-8")) 4096)
      (.assertIn self rfc-claim acceptance)
      (setv [_ retry-wire] (public-field self retry))
      (.assertEqual self retry-wire wire "A context read must keep the exact public selection")
      (.assertNotIn self fresh-private first)
      (.assertIn self fresh-private retry "Private mail must refresh independently of the public snapshot")
      (for [request [first retry] marker [overflow unrelated board-private tail late-public]]
        (.assertNotIn self marker request f"Planning leaked {marker}")))))
