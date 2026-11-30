(import hy sqlite3 subprocess unittest)
(import contextlib [closing])
(import pathlib [Path])
(import tempfile [TemporaryDirectory])
(import agent_forms [source-of])
(import mail_store :as mail)
(import review_board :as review)
(import test_board_signals [expected])
(import test_project_public_planning [backend])
(import test_project_topic_reply [host other-topic])

(setv fresh "unadmitted@progp.test" setting "articoder.reviewBoardUpstream" vote "+1")

(defn git [root #* args]
  (subprocess.run ["git" "-C" (str root) #* args] :check True))

(defn make-board [case]
  (setv temp (TemporaryDirectory))
  (.addCleanup case temp.cleanup)
  (setv root (.resolve (Path temp.name)))
  (git root "init" "--quiet")
  (setv path (review.board-file root backend)
        db (mail.open-mail (str path) (review.board-identity backend)))
  (.addCleanup case db.close)
  (with [db]
    (for [topic [review.board other-topic] actor [host review.desktop-reader]]
      (.execute db "INSERT INTO members(topic,actor) VALUES (?,?)" [(source-of topic) actor]))
    (mail.subscribe! db review.desktop-reader review.board '(finding _))
    (mail.subscribe! db review.desktop-reader review.board '(rfc _))
    (mail.subscribe! db review.desktop-reader other-topic '_)
    (setv visible (mail.send! db "visible-post" host review.board '(finding "Ready"))
          filtered (mail.send! db "filtered-post" host review.board '(note "Not a finding"))
          elsewhere (mail.send! db "other-topic-post" host other-topic '(finding "Ready"))
          private (mail.send! db "private-post" host review.desktop-reader '(finding "Ready"))))
  [root path db visible filtered elsewhere private])

(defn roster [db]
  (lfor table ["members" "subscriptions"]
    (list (.execute db (+ "SELECT * FROM " table " ORDER BY rowid")))))

(defn signal-row [db event]
  (.fetchone (.execute db "SELECT topic,parent,actor,mark FROM signal_events WHERE event=?" [event])))

(defn rejection [case invoke]
  (try
    (.assertIsNone case (invoke) "An unavailable post must not return a tally")
    None
    (except [error [ValueError PermissionError]]
      #((type error) (str error)))))

(defclass FixturePreflight [unittest.TestCase]
  (defn test_committed_board_and_signal_store [self]
    (setv [root path db visible filtered elsewhere private] (make-board self)
          route (source-of review.board))
    (self.assertTrue (review.board-identity? db backend))
    (self.assertEqual (.fetchone (.execute db "SELECT id FROM messages WHERE event=?" ["visible-post"])) #(visible))
    (self.assertIsNotNone (review.board-reply-context root backend host visible))
    (self.assertIsNone (review.board-reply-context root backend fresh visible))
    (git root "config" "--local" setting (str root))
    (self.assertTrue (review.shared-board? root backend path))
    (with [reader (closing (sqlite3.connect (+ (.as-uri path) "?mode=ro") :uri True))]
      (self.assertEqual (mail.signal-tally reader review.board visible) (expected visible 0 0 [])))
    (defn authorize []
      (self.assertTrue db.in-transaction)
      (self.assertTrue (mail.member? db host route)))
    (mail.record-signal! db authorize "fixture-vote" host review.board visible vote)
    (self.assertEqual (signal-row db "fixture-vote") #(route visible host vote))
    (self.assertEqual (mail.signal-tally db review.board visible) (expected visible 1 0 []))))

(defclass CheckedBoardReactions [unittest.TestCase]
  (defn test_reactions_follow_current_main_board_access [self]
    (setv tally (getattr review (hy.mangle "board-tally") None)
          signal (getattr review (hy.mangle "board-signal!") None))
    (self.assertTrue (callable tally) "review_board must expose board-tally")
    (self.assertTrue (callable signal) "review_board must expose board-signal!")
    (setv [root path db visible filtered elsewhere private] (make-board self)
          route (source-of review.board) original-roster (roster db)
          zero (expected visible 0 0 []) one (expected visible 1 0 [])
          denied-event "denied-board-vote" event "host-bound-checked-vote")
    (defn denied [actor parent]
      #((rejection self (fn [] (tally root backend actor parent)))
        (rejection self (fn [] (signal root backend actor parent vote denied-event)))))

    (setv legacy (list (.iterdump db)))
    (try
      (.chmod path 0o400)
      (self.assertEqual (tally root backend host visible) zero)
      (finally (.chmod path 0o600)))
    (self.assertEqual (list (.iterdump db)) legacy)
    (self.assertEqual (tally root backend host filtered) (expected filtered 0 0 []))
    (setv opaque (denied fresh visible))
    (git root "config" "--local" setting (str root))
    (self.assertEqual (tally root backend fresh visible) zero)
    (for [parent [filtered elsewhere private 9223372036854775807]]
      (self.assertEqual (denied fresh parent) opaque))
    (for [parent [elsewhere private 9223372036854775807]]
      (self.assertEqual (denied host parent) opaque))
    (for [parent [True 0 -1 9223372036854775808 "1"]]
      (denied host parent))

    (self.assertEqual (signal root backend fresh visible vote event) one)
    (self.assertEqual (tally root backend host visible) one)
    (self.assertEqual (tally root backend fresh visible) one)
    (self.assertEqual (signal-row db event) #(route visible fresh vote))
    (self.assertIsNone (review.board-reply-context root backend fresh visible))
    (self.assertFalse (mail.member? db fresh route))
    (self.assertEqual (roster db) original-roster)

    (git root "config" "--local" "--unset" setting)
    (self.assertEqual (denied fresh visible) opaque)
    (git root "config" "--local" setting (str root))
    (with [db]
      (.execute db "DELETE FROM subscriptions WHERE topic=? AND actor=? AND pattern=?"
        [route review.desktop-reader (source-of '(finding _))]))
    (self.assertEqual (denied fresh visible) opaque)
    (with [db]
      (mail.subscribe! db review.desktop-reader review.board '(finding _)))
    (self.assertEqual (tally root backend fresh visible) one)
    ;; Leave the matching subscription in place to isolate membership revocation.
    (.execute db "PRAGMA foreign_keys=OFF")
    (with [db]
      (.execute db "DELETE FROM members WHERE topic=? AND actor=?" [route review.desktop-reader]))
    (self.assertEqual (denied fresh visible) opaque)
    (self.assertEqual (tally root backend host visible) one)
    (with [db]
      (.execute db "UPDATE run SET identity=? WHERE singleton=1" [(review.board-identity (+ backend "-other"))]))
    (self.assertEqual (denied host visible) opaque)
    (self.assertIsNone (signal-row db denied-event))

    (setv empty (/ root "empty-project"))
    (.mkdir empty)
    (git empty "init" "--quiet")
    (setv absent (review.board-file empty backend :create False))
    (self.assertEqual (rejection self (fn [] (tally empty backend host visible))) (get opaque 0))
    (self.assertEqual (rejection self (fn [] (signal empty backend host visible vote "absent-board-vote"))) (get opaque 1))
    (self.assertFalse (.exists absent.parent))))
