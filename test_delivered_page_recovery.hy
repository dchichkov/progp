(import unittest)
(import test_acceptance_context_recovery [run-case read-form miss-batch decorated binding-peer expected records suggestions field page-form assert-allowance assert-finished])

(setv page ["answer.hy" 1 80])

(defclass FixturePreflight [unittest.TestCase]
  (defn test_page_then_peer_in_pinned_repair [self]
    (defn respond [index prompt]
      (cond (= index 0) (read-form page)
            (= index 1) (read-form binding-peer)))
    (setv result (run-case respond) prompts (get result "prompts"))
    (assert-finished self result)
    (.assertEqual self (len prompts) 3)
    (.assertNotIn self ":decorated-body-921" (get prompts 0))
    (.assertNotIn self (get (expected binding-peer) "text") (get prompts 0))
    (.assertEqual self (records (get prompts 1)) [(expected page)])
    (.assertCountEqual self (records (get prompts 2)) [(expected page) (expected binding-peer)])
    (assert-allowance self (get prompts 2) 2)))

(defclass DeliveredPageRecovery [unittest.TestCase]
  (defn test_item_two_miss_after_first_page [self]
    (for [retry-peer [True False]]
      (with [(.subTest self :retry_peer retry-peer)]
        (defn respond [index prompt]
          (cond (= index 0) (read-form page)
                (= index 1) (miss-batch decorated binding-peer 2)
                (and (= index 2) retry-peer) (read-form binding-peer)))
        (setv result (run-case respond) prompts (get result "prompts"))
        (.assertGreaterEqual self (len prompts) 3 (get result "detail"))
        (setv correction (get prompts 2) diagnostic (or (field correction "context_read_error") ""))
        (.assertIn self (get page 0) diagnostic)
        (.assertRegex self (.sub page-form "" diagnostic) r"(?i)\b(?:request|read|item|entry|element|lookup|position|index|excerpt)\b[^0-9\n]{0,24}2\b")
        (for [offer (suggestions correction)]
          (.assertFalse self (and (= (.group offer 1) (get page 0)) (= (.group offer 2) "1") (>= (int (.group offer 3)) 80))
            "Do not offer the already delivered first page as a retry."))
        (.assertRegex self diagnostic r"(?i)\b(?:already|previously|prior|previous|delivered|received|returned|shown|earlier|history)\b")
        (.assertRegex self diagnostic r"(?i)(?:\b1\b[^\n\d]{1,32}\b80\b|\bfirst\s+80\s+lines\b)")
        (.assertEqual self (records correction) [(expected page)])
        (.assertNotIn self (get (expected binding-peer) "text") correction)
        (assert-allowance self correction 3)
        (assert-finished self result)
        (.assertEqual self (len prompts) (if retry-peer 4 3))
        (when retry-peer
          (setv resumed (get prompts 3))
          (.assertCountEqual self (records resumed) [(expected page) (expected binding-peer)])
          (assert-allowance self resumed 2))))))
