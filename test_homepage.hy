(import unittest)
(import homepage [page])

(defclass TestHomepage [unittest.TestCase]
  (defn test_landing [self]
    (setv [status body] (page "/"))
    (.assertEqual self status 200)
    (for [needle ["Who codes" "the coder?" "Ars se ipsam emendat." "Run the self-edit" "prog form judge edit fuel" "Codex in ChatGPT Desktop" "over SSH"]]
      (.assertIn self needle body)))

  (defn test_writer_edits_itself_then_repairs_the_seed [self]
    (for [[stage label] [["seed" "first try returns 4"] ["revise" "min gap <mark>2</mark>"] ["apply" "<output>5</output>"]]]
      (setv [status body] (page (+ "/?example=" stage)))
      (.assertEqual self status 200)
      (.assertIn self label body)))

  (defn test_earlier_example_links [self]
    (for [[name expected] [["arithmetic" 7] ["clamp" 5] ["score" 7]]]
      (setv [status body] (page (+ "/?example=" name)))
      (.assertEqual self status 200)
      (.assertIn self f"<output>{expected}</output>" body)))

  (defn test_rejects_invalid_choices [self]
    (for [target ["/?example=%3Cscript%3E" "/?example=" "/?example=revise&example=apply" "/?eval=raw"]]
      (setv [status body] (page target))
      (.assertEqual self status 400)
      (.assertNotIn self "<script>" body)
      (.assertNotIn self "<output>" body)))

  (defn test_missing_and_oversized [self]
    (.assertEqual self (get (page "/missing") 0) 404)
    (.assertEqual self (get (page (+ "/?example=" (* "s" 2100))) 0) 414)))

(when (= __name__ "__main__") (unittest.main))
