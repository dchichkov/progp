(import hy subprocess unittest)
(import contextlib [closing])
(import pathlib [Path])
(import tempfile [TemporaryDirectory])
(import agent_forms [source-of])
(import mail_store [open-mail send!])
(import review_board [board board-file board-identity board-page board-reply-context desktop-reader])

(setv backend "thread-pagination-fixture"
      author "author@progp.test"
      reviewer "reviewer@progp.test")

(defn save-post [path event destination body [parent None]]
  (with [db (closing (open-mail path (board-identity backend)))]
    (with [db]
      (setv post-id (send! db event author destination body))
      (when (is-not parent None)
        (.execute db "UPDATE messages SET parent=? WHERE id=?" [parent post-id]))
      post-id)))

(defn publisher [case root parent]
  (setv context (board-reply-context root backend reviewer))
  (.assertIsInstance case context tuple)
  (.assertEqual case (len context) 2)
  (setv [post publish] context)
  (.assertEqual case (int (get post 1)) parent)
  (.assertTrue case (callable publish))
  publish)

(defn check-page [case page expected cursor]
  (.assertIsInstance case page hy.models.Expression)
  (.assertGreaterEqual case (len page) 4)
  (setv notices (get page 2))
  (.assertEqual case (get notices 0) (hy.models.Symbol "notices"))
  (.assertEqual case (lfor notice (cut notices 1 None)
                       [(int (get notice 1)) (str (get notice 9))])
                expected)
  (.assertEqual case (get page 3) (hy.as-model `(cursor ~cursor))))

(defn exercise-thread [case]
  (setv temp (TemporaryDirectory))
  (.addCleanup case temp.cleanup)
  (subprocess.run ["git" "-C" temp.name "init" "--quiet"] :check True :capture-output True)
  (setv root (Path temp.name)
        path (board-file root backend)
        route (source-of board))
  (with [db (closing (open-mail path (board-identity backend)))]
    (with [db]
      (.executemany db "INSERT INTO members(topic,actor) VALUES (?,?)"
        [[route author] [route reviewer] [route desktop-reader]])))
  (setv older (save-post path "older" board "Older discussion")
        publish-older (publisher case root older)
        newer (save-post path "newer" board "Newer discussion")
        publish-newer (publisher case root newer)
        first-five [])
  (for [n (range 1 6)]
    (setv body f"matching reply {n}")
    (.append first-five [(publish-older f"reply-{n}" body older) body]))
  (setv fifth (get first-five -1 0))
  (for [noise [(publish-newer "newer-reply" "matching newer discussion reply" newer)
                (save-post path "private-reply" reviewer "matching private reply" older)
                (publish-older "filter-miss" "unrelated reply" older)]]
    (.assertGreater case noise fifth))
  (defn read-thread [cursor]
    (board-page root backend desktop-reader board cursor "matching" older))
  (setv exact-page (read-thread 0))
  (check-page case exact-page first-five fifth)
  (setv sixth-body "matching reply 6"
        sixth (publish-older "reply-6" sixth-body older)
        first-page (read-thread 0))
  (.assertGreater case sixth fifth)
  (check-page case first-page first-five fifth)
  (setv last-page (read-thread (int (get first-page 3 1))))
  (check-page case last-page [[sixth sixth-body]] sixth)
  [exact-page first-page last-page])

(defclass FixturePreflight [unittest.TestCase]
  (defn test_older_thread_pages_with_filter_and_cursor [self]
    (exercise-thread self)))

(defclass ReviewBoardThreadHasMore [unittest.TestCase]
  (defn test_only_matching_direct_replies_count_toward_has_more [self]
    (setv [exact-page first-page last-page] (exercise-thread self))
    (for [[scenario page more] [["exactly five" exact-page False]
                                ["six with one remaining" first-page True]
                                ["last reply" last-page False]]]
      (with [(self.subTest :scenario scenario)]
        (.assertEqual self (len page) 5 "A parent-scoped cursor page must append a has-more field")
        (.assertEqual self (get page 4) (hy.as-model `(has-more ~more)))))))