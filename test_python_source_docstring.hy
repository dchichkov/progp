(import json unittest)
(import coder_context [compact for-stage read])

(defclass PythonSourceDocstring [unittest.TestCase]
  (defn test_lines_of_a_docstring_do_not_end_a_class_or_name_methods [self]
    (setv lines ["class Lamp:" "    \"\"\"A multi-line description."
                 "class NotARealClass:" "    def imaginary(self):"
                 "raw text at column one" "    \"\"\""
                 "    async def glow(self, value):" "        return value"
                 "" "def switch(lamp):" "    return lamp"]
          source (+ (.join "\n" lines) "\n" (* "# pad the source with normal comments\n" 180))
          file "lamp.py")
    (for [stage ["plan" "test" "edit"]]
      (setv ctx (for-stage "project" "Locate class methods." stage {"sources" {file source}})
            ctx (if (= stage "edit") (compact ctx "sources" "edit-index") ctx)
            view (get (json.loads (. (.field ctx "sources") view)) file)
            coords (.get view "locations" []))
      (.assertIn self ["glow" 7] coords "A class docstring must not hide the method that follows it.")
      (.assertIn self ["switch" 10] coords)
      (.assertEqual self (get (read ctx "sources" file 7 1) "text") (get lines 6))
      (.assertFalse self (any (gfor [name n] coords :if (in name ["NotARealClass" "imaginary"]) True))))))
