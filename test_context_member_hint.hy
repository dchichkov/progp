(import json re unittest hy)
(import pathlib [Path])
(import project_agent [ProjectContextError ask])

(defn prompt-body [prompt]
  (json.loads (get (.split prompt "\n" 2) 2)))

(defn run-ask [backend payload]
  (ask {:invoke backend :report {"requests" []} :confirm-tokens 100000}
       "test" "Return (done)." payload))

(defclass ContextMemberHintTest [unittest.TestCase]
  (defn test_coder_recovers_on_the_next_turn [self]
    (setv root (getattr (.resolve (Path __file__)) "parent")
          names ["project_agent.hy" "coder_context.py"]
          sources (dfor name names name (.read-text (/ root name) :encoding "utf-8"))
          requests []
          member None)
    (defn backend [_ prompt]
      (nonlocal member)
      (setv body (prompt-body prompt))
      (.append requests body)
      (cond
        (= (len requests) 1)
          {"source" "(context-read \"sources\" \"missing.arti\" 1 10)" "fixture" True}
        (= (len requests) 2)
          (do
            (setv correction (.get body "context_read_error" ""))
            (for [name names] (self.assertIn name correction))
            (self.assertNotIn "GUIDELINES.md" correction)
            (self.assertNotIn "requested_excerpt" body)
            (setv member (min names :key (fn [name] (.index correction name))))
            {"source" (.format "(context-read \"sources\" {} 1 100)" (json.dumps member))
             "fixture" True})
        True
          (do
            (self.assertEqual (len requests) 3)
            (self.assertIn "requested_excerpt" body)
            (setv excerpt (get body "requested_excerpt")
                  lines (.splitlines (get sources member)))
            (self.assertEqual (.get excerpt "field") "sources")
            (self.assertEqual (.get excerpt "member") member)
            (self.assertEqual (.get excerpt "start") 1)
            (self.assertEqual (.get excerpt "total_lines") (len lines))
            (self.assertEqual (.get excerpt "text") (.join "\n" (cut lines 0 80)))
            (self.assertEqual (.get excerpt "remaining_reads") 3)
            {"source" "(done)" "fixture" True})))
    (self.assertEqual
      (run-ask backend {"sources" sources
                        "documents" {"GUIDELINES.md" (.read-text (/ root "GUIDELINES.md") :encoding "utf-8")}})
      (hy.read "(done)"))
    (self.assertEqual (len requests) 3))

  (defn test_hint_is_bounded_and_stable_without_granting_an_extra_correction [self]
    (setv names (lfor i (range 200) (.format "source-{:03d}.arti" i))
          hints [])
    (for [order [names (list (reversed names))]]
      (setv requests [])
      (defn backend [_ prompt]
        (.append requests (prompt-body prompt))
        {"source" "(context-read \"sources\" \"missing.arti\" 1 10)" "fixture" True})
      (with [error (self.assertRaises ProjectContextError)]
        (run-ask backend {"sources" (dict.fromkeys order "(done)")}))
      (self.assertIn "Invalid context read after correction" (str error.exception))
      (self.assertEqual (len requests) 2)
      (setv hint (re.findall "source-[0-9]{3}[.]arti"
                             (.get (get requests 1) "context_read_error" "")))
      (self.assertGreater (len hint) 0)
      (self.assertLess (len hint) (len names))
      (self.assertEqual (len hint) (len (set hint)))
      (self.assertTrue (.issubset (set hint) (set names)))
      (.append hints hint))
    (self.assertEqual (get hints 0) (get hints 1)))

  (defn test_scalar_field_still_gets_member_feedback [self]
    (setv requests [])
    (defn backend [_ prompt]
      (setv body (prompt-body prompt))
      (.append requests body)
      (if (= (len requests) 1)
        {"source" "(context-read \"goal\" \"missing.arti\" 1 10)" "fixture" True}
        (do
          (setv correction (.get body "context_read_error" ""))
          (self.assertRegex correction "(?i)member|mapping|scalar")
          (self.assertNotIn "project_agent.hy" correction)
          (self.assertNotIn "requested_excerpt" body)
          {"source" "(done)" "fixture" True})))
    (self.assertEqual
      (run-ask backend {"goal" "Explain the context read."
                        "sources" {"project_agent.hy" "(require coder [defagent])"}})
      (hy.read "(done)"))
    (self.assertEqual (len requests) 2)))
