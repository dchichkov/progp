(import hy re tempfile unittest)
(import pathlib [Path])
(import agent_forms [source-of])
(import chat_agent [respond])
(import review_board [board])
(import turn_forms [turn-field])

(setv read-prefix (+ r"\(read-since\s+" (re.escape (source-of (hy.as-model board))) r"\s+"))
(setv original-form (+ read-prefix r"0\s*\)"))
(setv filtered-form (+ read-prefix r"[0-9]+\s+\x22(?:[^\x22\\]|\\.)+\x22\s*\)"))

(defn archive-menus [case]
  (setv prompts [] answer "Ready to search the archive.")
  (defn invoke [_policy prompt]
    (.append prompts prompt)
    (setv patterns (list (turn-field (hy.read prompt) (hy.models.Symbol "reply-with"))))
    (.assertEqual case (len patterns) 1)
    {"source" (.replace (source-of (get patterns 0)) "(text answer)" (hy.repr answer))})
  (with [directory (tempfile.TemporaryDirectory)]
    (setv root (Path directory))
    (setv harness (respond None root "archive-harness" "inspect" "(inspect harness)" [] "fixture"))
    (.assertEqual case (respond invoke root "archive-model" "ask" "How can I search the message archive?" []) answer))
  (.assertEqual case (len prompts) 1)
  (setv menus [["(inspect harness)" harness] ["model prompt" (get prompts 0)]])
  (for [[name menu] menus]
    (.assertRegex case menu original-form (+ name " should retain the two-argument read-since example")))
  menus)

(defclass FixturePreflight [unittest.TestCase]
  (defn test_existing_archive_menus [self]
    (archive-menus self)))

(defclass ArchiveFilterDiscoveryTest [unittest.TestCase]
  (defn test_both_menus_advertise_the_literal_filter [self]
    (for [[name menu] (archive-menus self)]
      (with [(.subTest self :menu name)]
        (.assertRegex self menu filtered-form
          (+ name " should also show read-since with a literal search string"))))))
