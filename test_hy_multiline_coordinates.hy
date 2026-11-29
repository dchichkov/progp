(import json unittest hy)
(import coder_context [compact for-stage read])

(defclass HyMultilineCoordinates [unittest.TestCase]
  (defn test_hy_docstrings_preserve_class_and_hide_declaration_lookalikes [self]
    (setv lines ["(defclass Sensor []" "  \"Observe the fixture."
                 "(defclass Mirage []" "  (defn illusion [self] 3))" "column zero in a string\""
                 "  (defn sample [self]" "    7))" "(defn test-value [] 8)"]
          file "sensor.hy" source (+ (.join "\n" lines) "\n" (* "; padding\n" 600)))
    ;; Ensure the document is a genuine Hy module without evaluating it.
    (.assertEqual self (len (list (hy.read-many source))) 2)
    (for [stage ["plan" "test" "edit"]]
      (setv ctx (for-stage "project" "Locate a pinned method." stage {"sources" {file source}})
            ctx (if (= stage "edit") (compact ctx "sources" "edit-index") ctx)
            locations (get (json.loads (. (.field ctx "sources") view)) file "locations"))
      (.assertIn self ["sample" 6] locations "A Hy docstring must not hide the next method.")
      (.assertIn self ["test-value" 8] locations)
      (.assertEqual self (get (read ctx "sources" file 6 1) "text") (get lines 5))
      (for [[name n] locations] (.assertNotIn self name ["Mirage" "illusion"])))))
