(import hy unittest)
(import contextlib [closing])
(import unittest.mock [patch])
(import agent_forms [source-of])
(import chat_agent [respond])
(import mail_store [member? open-mail send! subscribe!])
(import review_board [board board-file board-identity board-reply-context desktop-reader])
(import test_project_public_planning [backend join-topic plan-turn])
(import test_project_topic_reply [fixture git host other-topic worker])

(setv setting "articoder.reviewBoardUpstream"
      early "before-start-public-suggestion-104"
      late "subsequent-public-finding-725"
      private "private-mail-on-shared-store-833"
      elsewhere "another-topic-only-937"
      fresh "unadmitted@progp.test")

(defn plan [case values actor name [root None]]
  (setv [folder source base #* _] values)
  (get (plan-turn case folder (or root source) base actor (+ "job-" name)) 0 0))

(defn chat [case values key [backend-name backend]]
  (setv [folder root #* _] values prompts [])
  (defn capture [policy prompt]
    (.append prompts prompt)
    (raise (RuntimeError "captured first Desktop input")))
  (with [_ (patch "chat_agent.project_root" root :create True)
         _ (.assertRaisesRegex case RuntimeError "captured first Desktop input")]
    (respond capture (/ folder "chats") "thread" key "Summarize the project board." [] backend-name))
  (.assertEqual case (len prompts) 1)
  (get prompts 0))

(defn filters [db actor]
  (lfor [pattern] (.execute db "SELECT pattern FROM subscriptions WHERE topic=? AND actor=? ORDER BY pattern"
                            [(source-of board) actor]) pattern))

(defclass FixturePreflight [unittest.TestCase]
  (defn test_real_turns_reach_provider [self]
    (with [values (fixture)]
      (.assertIn self "topic_fixture_value.hy" (plan self values worker "setup"))
      (.assertIn self "Summarize the project board." (chat self values "setup")))))

(defclass DefaultBoardFeed [unittest.TestCase]
  (defn test_default_subscriptions_and_frozen_turns [self]
    (with [values (fixture)]
      (setv [folder root base path #* _] values narrow "filtered@progp.test")
      (with [db (closing (open-mail path (board-identity backend)))]
        (with [db]
          (join-topic db board narrow)
          (subscribe! db narrow board '(finding _))
          (join-topic db other-topic desktop-reader)
          (subscribe! db desktop-reader other-topic '_)
          (send! db "private" host desktop-reader `(note ~private))
          (send! db "elsewhere" host other-topic `(suggestion ~elsewhere))
          (send! db "early" host board `(suggestion ~early)))
        (setv p (plan self values worker "first") c (chat self values "first"))
        (with [db] (setv arrival (send! db "late" host board `(finding ~late))))
        (.assertEqual self c (chat self values "first"))
        (for [prompt [p c (plan self values worker "second") (chat self values "second")]]
          (.assertEqual self (.count prompt early) 1)
          (.assertIn self host prompt)
          (.assertNotIn self private prompt)
          (.assertNotIn self elsewhere prompt))
        (for [prompt [p c]] (.assertNotIn self late prompt))
        (for [actor [worker desktop-reader]]
          (.assertEqual self (filters db actor) ["_"])
          (.assertEqual self (.fetchone (.execute db "SELECT count(*) FROM inbox WHERE actor=? AND message=?" [actor arrival])) #(1)))
        (setv filtered (plan self values narrow "narrow"))
        (.assertIn self late filtered)
        (.assertNotIn self early filtered)
        (.assertEqual self (filters db narrow) ["(finding _)"])
        (.assertIn self late (chat self values "third"))
        (.assertIn self late (plan self values worker "third")))))

  (defn test_configured_read_only_feed_is_limited_to_its_project [self]
    (with [values (fixture)]
      (setv [folder root base path #* _] values clone (/ folder "other") linked (/ folder "linked"))
      (with [db (closing (open-mail path (board-identity backend)))]
        (with [db]
          (join-topic db other-topic desktop-reader)
          (subscribe! db desktop-reader other-topic '_)
          (send! db "early" host board `(suggestion ~early))
          (send! db "elsewhere" host other-topic `(suggestion ~elsewhere))
          (send! db "private" host desktop-reader `(note ~private)))
        (git root "clone" "--quiet" (str root) (str clone))
        (git root "worktree" "add" "--quiet" "--detach" (str linked) base)
        (.assertNotIn self early (plan self values fresh "before-opt-in"))
        (git root "config" "--local" setting (str root))
        (for [[name where] [["main" root] ["linked" linked]]]
          (setv prompt (plan self values fresh name where))
          (.assertIn self early prompt)
          (.assertNotIn self private prompt)
          (.assertNotIn self elsewhere prompt))
        (.assertNotIn self early (plan self values fresh "unbound" clone))
        (.assertFalse self (.exists (board-file clone backend :create False)))
        (.assertNotIn self early (chat self values "other-backend" "different"))
        (.assertFalse self (.exists (board-file root "different" :create False)))
        (.assertFalse self (member? db fresh (source-of board)))
        (.assertFalse self (filters db fresh))
        (.assertIsNone self (board-reply-context root backend fresh))
        (with [db]
          (.execute db "DELETE FROM subscriptions WHERE topic=? AND actor=?" [(source-of board) desktop-reader])
          (.execute db "DELETE FROM members WHERE topic=? AND actor=?" [(source-of board) desktop-reader]))
        (.assertNotIn self early (plan self values fresh "revoked"))))))
