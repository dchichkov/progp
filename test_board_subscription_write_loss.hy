(import unittest)
(import contextlib [closing])
(import agent_forms [source-of])
(import mail_store [open-mail send! subscribe!])
(import review_board [board board-identity])
(import test_default_review_board_feed [filters plan])
(import test_project_public_planning [backend])
(import test_project_topic_reply [fixture host other-topic worker])

(defclass FixturePreflight [unittest.TestCase]
  (defn test_fixture_has_a_real_public_planner [self]
    (with [values (fixture)]
      (self.assertIn "topic_fixture_value.hy" (plan self values worker "unlocked")))))

(defclass ExistingSubscriptions [unittest.TestCase]
  (defn test_other_subscription_still_reaches_planner_while_default_write_is_locked [self]
    (with [values (fixture)]
      (setv path (get values 3)
            keep "held-writer-visible-rfc-932" drop "held-writer-filtered-463"
            main "held-writer-new-main-738")
      (with [db (closing (open-mail path (board-identity backend)))]
        (with [db]
          (subscribe! db worker other-topic '(rfc _))
          (send! db "other-rfc-control" host other-topic `(rfc ~keep))
          (send! db "other-note-control" host other-topic `(note ~drop))
          (send! db "main-control" host board `(rfc ~main)))
        (.execute db "BEGIN IMMEDIATE")
        (try
          (setv during (plan self values worker "busy"))
          (self.assertIn keep during)
          (self.assertNotIn drop during)
          (self.assertNotIn main during)
          (self.assertEqual (filters db worker) [])
          (finally (.rollback db)))
        (setv after (plan self values worker "released"))
        (self.assertIn keep after)
        (self.assertIn main after)
        (self.assertNotIn drop after)
        (self.assertEqual (filters db worker) ["_"])))))
