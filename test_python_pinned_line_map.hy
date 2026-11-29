(import json unittest)
(import coder_context [compact for-stage read])

(defclass PythonPinnedLineMap [unittest.TestCase]
  (defn test_ast_locations_use_the_same_lines_as_the_reader [self]
    (setv source (+ "# split this comment\finto another view line\r\n"
                    "class Gauge:\r\n    def sample(self):\r\n        return 7\r\n"
                    "\fdef value():\n    return 8\n" (* "# padding\n" 600))
          file "gauge.py")
    (for [stage ["plan" "test" "edit"]]
      (setv ctx (for-stage "project" "Inspect the pinned Python source." stage {"sources" {file source}})
            ctx (if (= stage "edit") (compact ctx "sources" "edit-index") ctx)
            view (get (json.loads (. (.field ctx "sources") view)) file))
      (for [[name line] [["Gauge" "class Gauge:"] ["sample" "    def sample(self):"] ["value" "def value():"]]]
        (setv position (+ 1 (.index (.splitlines source) line)))
        (.assertIn self [name position] (get view "locations") "Use pinned splitlines coordinates for Python declarations.")
        (.assertEqual self (get (read ctx "sources" file position 1) "text") line)))))
