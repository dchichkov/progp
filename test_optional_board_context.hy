(import unittest hy)
(import contextlib [closing])
(import unittest.mock [patch])
(import chat_agent [respond observed-prompt])
(import mail_store [open-mail send!])
(import review_board [board board-identity])
(import test_project_topic_reply [fixture host])

(setv cap 98304 marker "newest-public-board-bulletin")

(defn first-input [values name message backend]
  (setv [folder root #* _] values received [])
  (defn capture [policy prompt]
    (.append received prompt)
    (raise (RuntimeError "recorded-provider-input")))
  (with [(patch "chat_agent.project_root" root)]
    (try (respond capture (/ folder name) "chat" "turn" message [] backend)
         (except [err RuntimeError] (when (!= (str err) "recorded-provider-input") (raise)))))
  (get received 0))

(defn publish [values]
  (with [db (closing (open-mail (get values 3) (board-identity "fixture"))) _ db]
    (for [n (range 5)]
      (setv text (+ marker "-" (str n) (* "q" 260)))
      (send! db (+ "bulletin-" (str n)) host board `(update ~text)))))

(defn message-with-space [values room]
  (setv small "近" base (first-input values "calibrate" small "no-board"))
  (+ small (* "x" (- cap (len (.encode base)) room))))

(defclass FixturePreflight [unittest.TestCase]
  (defn test_ordinary_chat_reaches_model_with_board_and_without [self]
    (with [values (fixture)]
      (publish values)
      (self.assertIn marker (first-input values "full" "A question." "fixture"))
      (self.assertNotIn marker (first-input values "empty" "A question." "no-board")))))

(defclass OptionalBoardContext [unittest.TestCase]
  (defn test_valid_message_survives_and_genuine_overflow_still_fails [self]
    (with [values (fixture)]
      (publish values)
      (setv text (message-with-space values 4)
            plain (first-input values "plain" text "no-board"))
      (self.assertEqual (len (.encode plain)) (- cap 4))
      (try (setv bounded (first-input values "bounded" text "fixture"))
           (except [err ValueError] (self.fail (+ "Optional board evidence hid a valid operator turn: " (str err)))))
      (self.assertIn text bounded)
      (self.assertNotIn marker bounded)
      (self.assertLessEqual (len (.encode bounded)) cap)
      (with [(self.assertRaises ValueError)]
        (first-input values "oversize" (+ text (* "z" 20)) "fixture"))))

  (defn test_notices_yield_to_a_required_follow_up_observation [self]
    (with [values (fixture)]
      (publish values)
      (setv text (message-with-space values 1000)
            observation (+ "observed-value-" (* "w" 440))
            observations [['observation "(inspect board)" observation]]
            plain (first-input values "plain-action" text "no-board"))
      (self.assertIn observation (observed-prompt plain observations 3))
      (try
        (setv first (first-input values "board-action" text "fixture")
              next-input (observed-prompt first observations 3))
        (except [err ValueError] (self.fail (+ "Optional board input displaced required evidence: " (str err)))))
      (self.assertIn (+ marker "-4") first)
      (self.assertLessEqual (len (.encode first)) cap)
      (self.assertIn text next-input)
      (self.assertIn observation next-input)
      (self.assertLessEqual (len (.encode next-input)) cap))))
