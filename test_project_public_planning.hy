(import hy unittest)
(import contextlib [closing])
(import unittest.mock [patch])
(import agent_forms [source-of])
(import identity [principal private-mail])
(import mail_store [member? open-mail read-since send! subscribe!])
(import project_agent [experiment])
(import project_fixture [check-fixture])
(import review_board [board board-file board-identity])
(import test_project_mail_snapshot [deliver])
(import test_project_topic_reply [fixture git host other-topic render strings worker])

(setv backend "fixture"
      subscription '(rfc _)
      revoked-topic '(topic "patches@progp.test" revoked-review)
      rfc "planning-rfc-correct-pinned-value-75b1"
      late "planning-rfc-late-confirmation-169e"
      filtered "planning-filtered-note-784d"
      host-only "planning-other-subscriber-rfc-9ca3"
      revoked "planning-revoked-topic-rfc-d60a"
      wrong-root "planning-other-repository-rfc-38b7"
      wrong-backend "planning-other-backend-rfc-ec95"
      private-late "planning-private-correction-4b01"
      private-host "planning-private-for-maintainer-a805"
      rfc-claim "Correct the pinned value as requested in the subscribed RFC"
      late-claim "Correct the pinned value with the late RFC confirmation"
      fallback "Add coverage for the pinned fixture value"
      stop "public planning fixture reached acceptance")

(defn publish-rfc [db topic marker]
  (send! db marker host topic (hy.as-model `(rfc ~marker))))

(defn join-topic [db topic #* actors]
  (for [actor actors]
    (.execute db "INSERT INTO members(topic,actor) VALUES (?,?)" [(source-of topic) actor])))

(defn seed-other-board [case root name marker]
  (with [db (closing (open-mail (board-file root name) (board-identity name)))]
    (with [db]
      (join-topic db board worker host)
      (subscribe! db worker board subscription)
      (publish-rfc db board marker))
    (.assertIn case marker (repr (read-since db worker board 0 subscription)))))

(defn plan-turn [case folder root base actor name [during-read None]]
  (setv planning [] acceptance [] claim fallback report None)
  (defn invoke [policy prompt]
    (nonlocal claim)
    (setv request (.join "\n" (strings [policy prompt])))
    (if (in "Return (milestone" request)
      (do
        (.append planning request)
        (when (= (len planning) 1)
          (setv claim (cond (in late request) late-claim (in rfc request) rfc-claim True fallback)))
        {"fixture" True
         "source" (if (and (is-not during-read None) (= (len planning) 1))
                    (do (during-read) "(context-read \"documents\" \"README.md\" 1 1)")
                    (render `(milestone ~claim ["topic_fixture_value.hy"] "Verify the pinned fixture value")))})
      (do
        (when (in "Return (acceptance" request) (.append acceptance request))
        (raise (RuntimeError stop)))))
  (with [_ (patch "project_agent.check_project" :side-effect check-fixture)]
    (try
      (setv report (experiment root base ["README.md"] "Choose the next milestone for the pinned value" invoke
                               (/ folder name) :actor actor :backend backend))
      (except [error RuntimeError]
        (unless (= (str error) stop) (raise)))))
  (.assertEqual case (len planning) (if (is during-read None) 1 2) (str report))
  (.assertEqual case (len acceptance) 1 (str report))
  (.assertIn case claim (get acceptance 0) "The recorded milestone must reach the real acceptance stage")
  #(planning (get acceptance 0)))

(defn exercise [case values]
  (setv [folder root base path _ _ actor] values
        author (principal host backend)
        sibling (/ folder "other-repo")
        revoked-route (source-of revoked-topic))
  (git root "clone" "--quiet" (str root) (str sibling))
  (seed-other-board case sibling backend wrong-root)
  (seed-other-board case root "other-fixture" wrong-backend)
  (with [db (closing (open-mail path (board-identity backend)))]
    (with [db]
      (subscribe! db worker board subscription)
      (subscribe! db host other-topic subscription)
      (join-topic db revoked-topic host worker)
      (subscribe! db worker revoked-topic subscription)
      (publish-rfc db revoked-topic revoked)
      ;; Remove the dependent subscription before membership, leaving the queued notice intact.
      (.execute db "DELETE FROM subscriptions WHERE topic = ? AND actor = ?" [revoked-route worker])
      (.execute db "DELETE FROM members WHERE topic = ? AND actor = ?" [revoked-route worker])
      (publish-rfc db board rfc)
      (publish-rfc db other-topic host-only)
      (send! db filtered host board (hy.as-model `(note ~filtered))))
    (.assertTrue case (member? db worker (source-of other-topic)))
    (.assertFalse case (member? db worker revoked-route))
    (.assertIn case revoked (repr (read-since db host revoked-topic 0 subscription)))
    (.assertIn case host-only (repr (read-since db host other-topic 0 subscription)))
    (.assertIn case filtered (repr (read-since db worker board 0)))
    (setv before (repr (read-since db worker board 0 subscription)))
    (.assertIn case rfc before)
    (.assertNotIn case filtered before)
    (.assertNotIn case late before))
  (deliver author author private-host private-host)

  (defn arrive []
    (with [db (closing (open-mail path (board-identity backend)))]
      (with [db] (publish-rfc db board late)))
    (deliver author actor private-late private-late))

  (setv [[first retry] first-acceptance] (plan-turn case folder root base actor "first-plan" arrive)
        [[next-turn] next-acceptance] (plan-turn case folder root base actor "next-plan"))
  (.assertIn case "requested_excerpt" retry "The planning retry must follow a real context read")
  (.assertIn case "Repair the fixture value from 1 to 2." retry)
  (with [db (closing (open-mail path (board-identity backend)))]
    (.assertIn case late (repr (read-since db worker board 0 subscription))))
  (.assertIn case private-late (repr (private-mail actor)))
  (.assertIn case private-host (repr (private-mail author)))
  #(first retry next-turn first-acceptance next-acceptance))

(defclass FixturePreflight [unittest.TestCase]
  (defn test_pinned_planning_and_mail_fixture [self]
    (with [values (fixture)]
      (exercise self values))))

(defclass PublicPlanning [unittest.TestCase]
  (defn test_subscription_snapshot_is_scoped_and_frozen_only_for_the_planning_turn [self]
    (with [values (fixture)]
      (setv [first retry next-turn first-acceptance next-acceptance] (exercise self values))
      (.assertIn self rfc first "Ordinary project planning omitted the coder's subscribed RFC")
      (.assertIn self rfc-claim first-acceptance)
      (.assertIn self rfc retry "A context read must retain the original public snapshot")
      (.assertNotIn self late first)
      (.assertNotIn self late retry "A matching RFC committed during the read belongs to a distinct planning turn")
      (.assertIn self late next-turn)
      (.assertIn self late-claim next-acceptance)
      (.assertNotIn self private-late first)
      (.assertIn self private-late retry "Freezing the public snapshot must not freeze private inbox refresh")
      (for [request [first retry next-turn]
            marker [filtered host-only revoked wrong-root wrong-backend private-host]]
        (.assertNotIn self marker request (+ "Planning leaked an out-of-scope notice: " marker))))))