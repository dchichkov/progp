(import hy unittest)
(import contextlib [closing])
(import unittest.mock [patch])
(import agent_forms [source-of])
(import chat_agent [respond])
(import mail_store [open-mail])
(import review_board [board board-identity desktop-reader])
(import test_project_topic_reply [fixture])
(import turn_forms [turn-field])

(defclass DesktopBoardSignals [unittest.TestCase]
  (defn test_visible_tally_and_replay_through_chat [self]
    (with [values (fixture)]
      (setv [folder root _ path post off-topic _] values)
      (with [_ (patch "chat_agent.project_root" root) _ (patch "chat_inspection.project_root" root)
             db (closing (open-mail path (board-identity "fixture")))]
        (defn turn [key text [invoke None] [writable True]]
          (respond invoke (/ folder "chat-mail") "thread" key text [] "fixture" writable))
        (defn signal [mark] (source-of `(signal! ~post ~mark)))
        (setv tally (source-of `(tally ~post))
              up (turn "up" (signal "+1")))
        (self.assertIn ":up 1 :down 0 :score 1" up)
        (turn "down" (signal "-1"))
        (self.assertEqual (turn "up" (signal "+1")) up)
        (self.assertIn ":up 0 :down 1 :score -1" (turn "fresh" tally))

        ;; A model-emitted effect can commit before its final answer is delivered.
        (setv inputs [])
        (defn interrupt [policy prompt]
          (.append inputs prompt)
          (if (= (len inputs) 1) {"source" (signal "+λ")} (raise (RuntimeError "lost answer"))))
        (with [(self.assertRaisesRegex RuntimeError "lost answer")]
          (turn "offer" "Volunteer here." interrupt))
        (self.assertIn (signal "+λ") (get inputs 0))
        (self.assertIn ":pledges 1" (get inputs 1))
        (defn finish [policy prompt]
          (self.assertEqual prompt (get inputs 1))
          (setv [pattern] (turn-field (hy.read prompt) 'reply-with))
          {"source" (.replace (source-of pattern) "(text answer)" "\"Offered fuel.\"")})
        (self.assertEqual (turn "offer" "Volunteer here." finish) "Offered fuel.")
        (setv result (turn "result" tally None False))
        (self.assertIn ":up 0 :down 1 :score -1 :pledges 1" result)
        (self.assertIn desktop-reader result)
        (setv menu (turn "writable-menu" "(inspect harness)"))
        (for [mark ["+1" "-1" "+λ"]] (self.assertIn (signal mark) menu))
        (self.assertIn ":score -1 :pledges 1" (turn "page" "(inspect board)" None False))
        (self.assertEqual (turn "eval" (source-of `(eval (tally ~post))) None False) result)
        (setv menu (turn "readonly" "(inspect harness)" None False))
        (self.assertIn "(tally 1)" menu)
        (self.assertNotIn "(signal!" menu)
        (with [(self.assertRaisesRegex ValueError "read-only")]
          (turn "denied" (signal "+1") None False))
        (with [(self.assertRaises ValueError)]
          (turn "off-topic" (source-of `(signal! ~off-topic "+1"))))
        (for [[idx form] (enumerate ['(signal! 1 +1) '(signal! 1 "+2") '(tally -1) '(tally 1 2)])]
          (with [(self.assertRaises ValueError)] (turn f"invalid-{idx}" (source-of form))))
        (self.assertEqual (turn "unchanged" tally) result)
        (self.assertEqual (.fetchone (.execute db "SELECT count(*) FROM messages WHERE destination=?"
                                              [(source-of board)])) #(1))))))
