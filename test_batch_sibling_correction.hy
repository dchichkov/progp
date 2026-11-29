(import json unittest hy)
(import project_agent [ask])

(defclass BatchSiblingCorrection [unittest.TestCase]
  (defn test_invalid_sibling_is_corrected_before_spending_a_read [self]
    (for [invalid ["(todo)" "17" "(context-read \"sources\" \"v.hy\")"]]
      (setv requests [] first "(context-read \"sources\" \"v.hy\" 1 1)"
            replies [(+ "(inspect " first " " invalid ")") first "(done)"])
      (defn supplied [policy prompt]
        (setv pos (len requests))
        (.append requests (json.loads (get (.split prompt "\n" 2) 2)))
        {"fixture" True "source" (get replies pos)})
      (setv answer (ask {:invoke supplied :report {"requests" []}}
                        "test" "Return a done form." {"sources" {"v.hy" "flame\n"}}))
      (.assertEqual self answer (hy.read "(done)") "Correct a malformed sibling in the source batch.")
      (.assertEqual self (len requests) 3)
      (setv [_ corrected recovered] requests)
      (.assertTrue self (.get corrected "context_read_error"))
      (.assertNotIn self "requested_excerpt" corrected)
      (.assertEqual self (get recovered "requested_excerpt" "text") "flame")
      (.assertEqual self (get recovered "requested_excerpt" "remaining_reads") 3))))
