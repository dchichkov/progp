(import json unittest)
(import pathlib [Path])
(import tempfile [TemporaryDirectory])
(import project_forms [read-response acceptance])

(defn pinned-sources []
  (setv source (.read-text (.with-name (Path __file__) "test_typed_bare_reply.hy") :encoding "utf-8")
        [shared preflight-marker tail] (.partition source "(defclass FixturePreflight")
        [preflight behavior-marker behavior] (.partition tail "(defclass TypedBareReply"))
  [(+ shared preflight-marker preflight) (+ shared behavior-marker behavior)])

(defn reply [name source-operand]
  (+ "(acceptance " (json.dumps name) " " source-operand ")"))

(defn tagged-source [source]
  (+ "#[witness[" source "]witness]"))

(defn decode [root raw]
  (setv form (read-response raw :lists True))
  [(str (get form 2)) (acceptance form root)])

(defclass FixturePreflight [unittest.TestCase]
  (defn test_pinned_sources_use_the_existing_quoted_contract [self]
    (with [directory (TemporaryDirectory)]
      (for [[index source] (enumerate (pinned-sources))]
        (setv name f"test_replayed_{index}.hy")
        (.assertIn self "(defclass " source)
        (.assertIn self "\n" source)
        (.assertNotIn self "]witness]" source)
        (.assertEqual self (get (decode (Path directory) (reply name (json.dumps source))) 0) source)))))

(defclass TaggedWitnessSource [unittest.TestCase]
  (defn test_tagged_sources_decode_like_quoted_sources [self]
    (with [directory (TemporaryDirectory)]
      (for [[index source] (enumerate (pinned-sources))]
        (with [(.subTest self :fixture index)]
          (setv root (Path directory)
                name f"test_replayed_{index}.hy"
                ordinary (decode root (reply name (json.dumps source))))
          (try
            (setv tagged (decode root (reply name (tagged-source source))))
            (except [error ValueError]
              (.fail self f"The project reply reader rejected the tagged source slot: {error}")))
          (.assertEqual self tagged ordinary)))))

  (defn test_tagged_source_does_not_relax_surrounding_reply_syntax [self]
    (setv source (get (pinned-sources) 0)
          name "test_replayed_0.hy"
          valid (reply name (tagged-source source)))
    (for [[label raw] [["unterminated" (reply name (+ "#[witness[" source))]
                      ["tagged filename" (+ "(acceptance " (tagged-source name) " " (json.dumps source) ")")]
                      ["other operation" (+ "(context-read " (tagged-source "sources") " \"\" 1 1)")]
                      ["reader syntax outside source" (+ valid " #_ (help)")]
                      ["second reply" (+ valid " (help)")]
                      ["oversize reply" (+ valid (* " " 65536))]
                      ["excess nesting" (+ (* "[" 33) valid (* "]" 33))]]]
      (with [(.subTest self :restriction label)]
        (.assertRaises self ValueError read-response raw :lists True)))))