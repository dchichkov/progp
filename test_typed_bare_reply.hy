(import hy unittest)
(import agent_forms [source-of])
(import turn_forms [turn-form turn-field validated-reply])
(require turn_forms [defturn])

(defturn review-turn [path]
  "reviewer" 'review
  `(review ~path (text sentence) (integer score 1 10)))

(setv bare "(review \"turn_forms.hy\" \"The reply keeps the path pinned.\" 8)")

(defn replay [response]
  (setv turn (review-turn "turn_forms.hy") recorded [])
  (defn provider [prompt]
    (.append recorded prompt)
    response)
  (setv raw (provider (source-of (turn-form turn [] '(patch "turn_forms.hy"))))
        reply (validated-reply turn.pattern (hy.read raw)))
  [(hy.read (get recorded 0)) reply])

(defclass FixturePreflight [unittest.TestCase]
  (defn test_recorded_provider_round_trip [self]
    (setv [prompt reply] (replay bare))
    (.assertEqual self (get (turn-field prompt 'reply-with) 0)
      '(review "turn_forms.hy" (text sentence) (integer score 1 10)))
    (.assertEqual self reply (hy.read bare))))

(defclass TypedBareReply [unittest.TestCase]
  (defn test_checked_rule_is_visible_in_the_model_turn [self]
    (setv [prompt reply] (replay bare)
          [_ echoed] (replay (+ "(reply-with " bare ")")))
    (.assertEqual self reply (hy.read bare))
    (.assertEqual self echoed reply)
    (.assertRaises self ValueError replay (.replace bare "turn_forms.hy" "programs.hy"))
    (.assertIn self '(reply-rule (bare-reply)) (list (cut prompt 2 None)))
    (.assertNotIn self "Omit the outer reply-with" (str (get (turn-field prompt 'syntax) 0)))))