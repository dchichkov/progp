(import hy subprocess unittest)
(import contextlib [closing])
(import inspect [signature])
(import pathlib [Path])
(import tempfile [TemporaryDirectory])
(import agent_forms [source-of])
(import mail_store [open-mail send!])
(import review_board [board board-file board-identity board-page board-reply-context desktop-reader])

(setv backend "thread-fixture"
      author "author@progp.test"
      reviewer "reviewer@progp.test"
      outsider "visitor@progp.test"
      other-topic '(topic "patches@progp.test" planning))

(defn setup-board [case]
  (setv temp (TemporaryDirectory))
  (.addCleanup case temp.cleanup)
  (subprocess.run ["git" "-C" temp.name "init" "--quiet"] :check True :capture-output True)
  (setv case.root (Path temp.name)
        case.path (board-file case.root backend)
        route (source-of board)
        other-route (source-of other-topic))
  (with [db (closing (open-mail case.path (board-identity backend)))]
    (with [db]
      (.executemany db "INSERT INTO members(topic,actor) VALUES (?,?)"
        [[route author] [route reviewer] [route desktop-reader]
         [other-route author] [other-route reviewer]])
      (setv case.older (send! db "first-post" author board "First public post")
            case.latest (send! db "second-post" author board "Second public post")
            case.private-id (send! db "private-post" author reviewer "Private fixture message")
            case.other-id (send! db "planning-post" author other-topic "Off-topic fixture message")))))

(defn check-context [case context expected-id]
  (.assertIsInstance case context tuple)
  (.assertEqual case (len context) 2)
  (setv [post publish] context)
  (.assertIsInstance case post hy.models.Expression)
  (.assertIsInstance case (get post 1) hy.models.Integer)
  (.assertEqual case (int (get post 1)) expected-id)
  (.assertTrue case (callable publish))
  context)

(defn publish-after-arrival [case context expected-parent]
  (setv [post publish] (check-context case context expected-parent))
  (with [db (closing (open-mail case.path (board-identity backend)))]
    (with [db]
      (setv newer (send! db "third-post" author board "New public post"))))
  (.assertGreater case newer case.latest)
  (check-context case (board-reply-context case.root backend reviewer) newer)
  (setv reply-id (publish "fixture-reply" "Fixture follow-up" (int (get post 1)))
        page (board-page case.root backend desktop-reader board)
        posts (dfor entry (cut (get page 2) 1 None) (int (get entry 1)) entry))
  (.assertIn case expected-parent posts)
  (.assertIn case newer posts)
  (.assertIn case reply-id posts)
  (setv reply (get posts reply-id))
  (.assertEqual case (get reply 7) (hy.as-model expected-parent))
  (.assertEqual case (get reply 9) (hy.as-model "Fixture follow-up")))

(defclass FixturePreflight [unittest.TestCase]
  (defn test_latest_context_can_publish_and_page_a_reply [self]
    (setup-board self)
    (publish-after-arrival self (board-reply-context self.root backend reviewer) self.latest)))

(defclass ReviewBoardThreadSelection [unittest.TestCase]
  (defn test_reopen_older_public_post_without_fallback [self]
    (setup-board self)
    (setv accepts-parent (try
      (.bind (signature board-reply-context) self.root backend reviewer self.older)
      True
      (except [TypeError] False)))
    (.assertTrue self accepts-parent "board-reply-context must accept an optional parent ID")
    (.assertLess self self.older self.latest)
    (setv selected (board-reply-context self.root backend reviewer self.older))
    (for [[reason actor parent] [["missing" reviewer (+ self.other-id 100)]
                                 ["private" reviewer self.private-id]
                                 ["off-topic" reviewer self.other-id]
                                 ["nonmember" outsider self.older]]]
      (with [(self.subTest :reason reason)]
        (.assertIsNone self (board-reply-context self.root backend actor parent))))
    (publish-after-arrival self selected self.older)))
