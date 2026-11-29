(import hy subprocess unittest)
(import pathlib [Path])
(import tempfile [TemporaryDirectory])
(import contextlib [closing])
(import unittest.mock [patch])
(import chat-agent mail-store)
(import agent-forms [source-of])
(import review-board [board board-file board-identity desktop-reader])

(setv backend "fixture"
      writer "writer@progp.test"
      needle "review[42]"
      send! (getattr mail-store (hy.mangle "send!")))

(defn publish [db event destination text [parent None]]
  (int (send! db event writer destination `(issue ~text) parent)))

(defn setup-board [case]
  (setv temp (TemporaryDirectory))
  (.addCleanup case temp.cleanup)
  (setv case.directory (Path temp.name)
        case.project (/ case.directory "project"))
  (subprocess.run ["git" "init" "-q" (str case.project)] :check True)
  (setv case.path (board-file case.project backend)
        other (hy.read "(topic \"patches@progp.test\" private)"))
  (with [db (closing (mail-store.open-mail case.path (board-identity backend)))]
    (with [db]
      (for [topic [board other]]
        (.execute db "INSERT INTO members VALUES (?,?)" #((source-of topic) writer)))
      (setv case.parent (publish db "rfc" board "generated RFC"))
      (for [i (range 6)]
        (setv case.before-reply (publish db f"early-{i}" board f"early public post {i}")))
      (setv case.reply (publish db "long-reply" board
                         (+ "generated long review: " (* "x" 1100) " " needle) case.parent)
            case.matches (+ [case.reply]
                            (lfor i (range 4)
                              (publish db f"match-{i}" board f"public match {i} {needle}"))))
      (publish db "dm-decoy" "owner@progp.test" (+ "private decoy " needle))
      (publish db "topic-decoy" other (+ "other-topic decoy " needle))
      (publish db "literal-decoy" board "same-topic decoy review4")
      (setv case.later (publish db "later-match" board (+ "later public match " needle))
            case.tail (lfor i (range 6)
                        (publish db f"tail-{i}" board f"recent public post {i}"))))))

(defn set-reader [case allowed]
  (with [db (closing (mail-store.open-mail case.path (board-identity backend)))]
    (with [db]
      (.execute db (if allowed "INSERT INTO members VALUES (?,?)"
                               "DELETE FROM members WHERE topic=? AND actor=?")
                   #((source-of board) desktop-reader)))))

(defn ask [case key command]
  (setv respond (getattr chat-agent "respond" None))
  (.assertTrue case (callable respond) "Desktop must expose chat_agent.respond")
  (with [(patch "chat_inspection.project_root" case.project)]
    (respond (fn [policy prompt] (.fail case "A direct Desktop command must not call the model"))
      case.directory "generated-review-thread" key command [] backend False)))

(defn read-command [cursor [filtered False]]
  (+ f"(eval (read-since (topic \"patches@progp.test\" review) {cursor}"
     (if filtered " \"review[42]\"" "") "))"))

(defn decode-page [case text]
  (.assertIsInstance case text str)
  (setv lines (.splitlines text))
  (.assertGreaterEqual case (len lines) 3 text)
  (.assertEqual case (get lines 0) "```lisp" text)
  (.assertEqual case (get lines -1) "```" text)
  (setv form (hy.read (.join "\n" (cut lines 1 -1))))
  (.assertEqual case (get form 0) 'board text)
  (.assertEqual case (get form 1) board text)
  (.assertEqual case (get form 2 0) 'notices text)
  (.assertEqual case (get form 3 0) 'cursor text)
  [(cut (get form 2) 1 None) (int (get form 3 1))])

(defn notice-ids [notices]
  (lfor notice notices (int (get notice 1))))

(defn check-long-reply [case notice]
  (.assertEqual case (int (get notice 1)) case.reply)
  (setv parent-key (hy.models.Keyword "in-reply-to")
        excerpt-key (hy.models.Keyword "body-excerpt"))
  (.assertIn case parent-key notice)
  (.assertEqual case (int (get notice (+ 1 (.index notice parent-key)))) case.parent)
  (.assertIn case excerpt-key notice)
  (setv excerpt (str (get notice (+ 1 (.index notice excerpt-key)))))
  (.assertIn case "generated long review:" excerpt)
  (.assertNotIn case needle excerpt))

(defn check-latest [case]
  (setv [notices cursor] (decode-page case (ask case "latest" "(inspect board)")))
  (.assertEqual case (notice-ids notices) (cut case.tail -5 None)))

(defclass FixturePreflight [unittest.TestCase]
  (defn test_generated_board_and_direct_desktop_read [self]
    (setup-board self)
    (with [(.assertRaisesRegex self ValueError "membership required")]
      (ask self "denied-unfiltered" (read-command self.before-reply)))
    (set-reader self True)
    (setv [notices cursor] (decode-page self (ask self "unfiltered" (read-command self.before-reply))))
    (.assertEqual self (notice-ids notices) self.matches)
    (check-long-reply self (get notices 0))
    (check-latest self)))

(defclass ReviewBoardFullBodyTest [unittest.TestCase]
  (defn test_literal_filter_matches_before_display_truncation [self]
    (setup-board self)
    (set-reader self True)
    (try
      (setv reply (ask self "filtered-first" (read-command 0 True)))
      (except [error ValueError]
        (.fail self f"Desktop read-since must accept a literal-text filter: {error}")))
    (setv [first-page cursor] (decode-page self reply))
    (.assertEqual self (notice-ids first-page) self.matches
      "The older reply must match its full stored body even though the match is absent from its excerpt")
    (check-long-reply self (get first-page 0))
    (setv [second-page next-cursor] (decode-page self (ask self "filtered-next" (read-command cursor True))))
    (.assertEqual self (notice-ids second-page) [self.later]
      "The returned cursor must find the later public match without returning private, other-topic, or nonliteral decoys")
    (check-latest self)
    (set-reader self False)
    (with [(.assertRaisesRegex self ValueError "membership required")]
      (ask self "denied-filtered" (read-command 0 True)))))
