(import json unittest hy)
(import project_agent [ask])

(setv member "batch-fixture.hy"
      source-lines ["(defn alpha []" "  :violet)" ""
                    "(defn beta []" "  :amber)" ""
                    "(defn gamma []" "  :teal)" ""
                    "(defn delta []" "  :indigo)"]
      pins [[7 2] [1 2] [10 2] [4 2]]
      done "(done)"
      excerpt-keys ["field" "member" "start" "total_lines" "text"])

(defn read-form [pin]
  (setv [start count] pin)
  (.format "(context-read \"sources\" {} {} {})" (json.dumps member) start count))

(defn batch-form [coordinates]
  (+ "(inspect " (.join " " (lfor pin coordinates (read-form pin))) ")"))

(defn prompt-body [prompt]
  (json.loads (get (.split prompt "\n" 2) 2)))

(defn recorded-ask [case replies]
  (setv prompts [])
  (defn backend [_ prompt]
    (setv index (len prompts))
    (.append prompts prompt)
    {"source" (if (< index (len replies)) (get replies index) done) "fixture" True})
  (try
    (setv answer
      (ask {:invoke backend :report {"requests" []} :confirm-tokens 100000}
           "test" "Return (done)." {"sources" {member (.join "\n" source-lines)}}))
    (except [error Exception]
      (case.fail (.format "ask rejected the recorded conversation after {} provider calls: {}"
                          (len prompts) error))))
  [answer prompts])

(defn expected-excerpt [pin]
  (setv [start count] pin
        offset (- start 1))
  {"field" "sources" "member" member "start" start "total_lines" (len source-lines)
   "text" (.join "\n" (cut source-lines offset (+ offset count)))})

(defn excerpt-value [record]
  (dfor key excerpt-keys key (.get record key)))

(defn delivered-excerpts [body]
  ;; Check the delivered records without requiring a particular batch envelope key.
  (setv records [])
  (defn visit [value]
    (cond
      (isinstance value dict)
        (if (and (= (.get value "field") "sources")
                 (all (gfor key excerpt-keys (in key value))))
            (.append records (excerpt-value value))
            (for [child (.values value)] (visit child)))
      (isinstance value list)
        (for [child value] (visit child))))
  (visit body)
  records)

(defn verify-standalone [case coordinates]
  (setv [answer prompts] (recorded-ask case (+ (lfor pin coordinates (read-form pin)) [done]))
        excerpts [])
  (case.assertEqual answer (hy.read done))
  (case.assertEqual (len prompts) (+ 1 (len coordinates)))
  (for [[index pin] (enumerate coordinates)]
    (setv body (prompt-body (get prompts (+ index 1))))
    (case.assertIn "requested_excerpt" body)
    (setv record (get body "requested_excerpt"))
    (case.assertEqual (excerpt-value record) (expected-excerpt pin))
    (case.assertEqual (.get record "remaining_reads") (- 3 index))
    (.append excerpts (excerpt-value record)))
  [answer prompts excerpts])

(defclass FixturePreflight [unittest.TestCase]
  (defn test_pinned_source_and_recorded_ask_contract [self]
    (verify-standalone self (cut pins 0 2))
    (verify-standalone self (cut pins 2 None))))

(defclass ContextReadBatchTest [unittest.TestCase]
  (defn test_inspect_delivers_the_same_excerpts_in_one_fewer_call [self]
    (setv coordinates (cut pins 0 2)
          [sequential-answer sequential-prompts sequential-excerpts] (verify-standalone self coordinates)
          [batch-answer batch-prompts] (recorded-ask self [(batch-form coordinates) done]))
    (self.assertEqual (len sequential-prompts) 3)
    (self.assertEqual (len batch-prompts) 2)
    (setv body (prompt-body (get batch-prompts 1))
          batch-excerpts (delivered-excerpts body))
    (self.assertNotIn "context_read_error" body)
    (self.assertTrue batch-excerpts "inspect must return source excerpt records before the final reply")
    (self.assertEqual batch-excerpts sequential-excerpts)
    (self.assertEqual batch-answer sequential-answer)
    (self.assertRegex (.replace (get batch-prompts 0) "\\n" " ")
                      r"\(inspect\s+\(context-read\b"))

  (defn test_duplicate_batch_is_atomic_and_remaining_reads_preserve_history [self]
    (setv first-pin (get pins 0)
          others (cut pins 1 None)
          [answer prompts] (recorded-ask self [(batch-form [first-pin first-pin])
                                               (read-form first-pin)
                                               (batch-form others)
                                               done]))
    (self.assertEqual (len prompts) 4)
    (setv correction (prompt-body (get prompts 1))
          standalone (prompt-body (get prompts 2))
          batched (prompt-body (get prompts 3)))
    (self.assertIn "context_read_error" correction)
    (self.assertEqual (delivered-excerpts correction) [])
    (self.assertIn "requested_excerpt" standalone)
    (setv record (get standalone "requested_excerpt"))
    (self.assertEqual (excerpt-value record) (expected-excerpt first-pin))
    (self.assertEqual (.get record "remaining_reads") 3)
    (self.assertNotIn "context_read_error" batched)
    (self.assertEqual (delivered-excerpts batched) (lfor pin [first-pin #* others] (expected-excerpt pin)))
    (self.assertEqual answer (hy.read done))))

(defclass MixedPinnedReads [unittest.TestCase]
  (defn test_a_batch_retains_the_earlier_excerpt_and_the_confirmed_payload [self]
    (setv work [] controls [] responses ["(context-read \"sources\" \"a.hy\" 2 1)"
      "(inspect (context-read \"sources\" \"b.hy\" 1 1) (context-read \"sources\" \"b.hy\" 2 1))" "(done)"]
      report {"requests" []})
    (defn invoke [_ prompt]
      (setv [_ instruction wire] (.split prompt "\n" 2) body (json.loads wire))
      (if (.startswith instruction "Large context.")
        (do (.append controls (get body "ref"))
            {"fixture" True "source" (.format "(confirm {})" (json.dumps (get body "ref")))})
        (do (.append work body)
            {"fixture" True "source" (get responses (- (len work) 1))})))
    (setv answer (ask {:invoke invoke :report report :confirm-tokens 1}
                      "test" "Return (done)." {"sources" {"a.hy" "alpha\nsecond" "b.hy" "bravo\nlast"}}))
    (.assertEqual self answer (hy.read "(done)") "Mixed pinned reads must return the final answer after delivering every excerpt.")
    (.assertEqual self (len work) 3)
    (setv rows [])
    (defn gather [v]
      (cond (isinstance v dict)
              (if (and (= (.get v "field") "sources") (in "text" v))
                (.append rows [(.get v "member") (.get v "start") (.get v "text")])
                (for [child (.values v)] (gather child)))
            (isinstance v list) (for [child v] (gather child))))
    (gather (get work -1))
    (.assertEqual self rows [["a.hy" 2 "second"] ["b.hy" 1 "bravo"] ["b.hy" 2 "last"]]
                       "A grouped read must retain earlier pinned text in the final prompt.")
    (.assertEqual self (lfor r (get report "requests") :if (= (.get r "stage") "test")
                             (get r "context" "confirmed_ref")) controls)))
