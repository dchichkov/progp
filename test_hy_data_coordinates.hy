(import json unittest hy)
(import coder_context [compact for-stage read])

(defclass HyQuotedDataLocations [unittest.TestCase]
  (defn test_template_forms_do_not_consume_public_declaration_slots [self]
    (setv mimics (lfor i (range 27) (.format "(defn template-{} [v] v)" i))
          lines ["(setv templates '[" #* mimics "])" "(defclass Sensor []"
                 "  (defn sample [self] 7))" "(defn actual [] 8)"]
          file "templates.hy" source (+ (.join "\n" lines) "\n" (* "; padding\n" 600)))
    (.assertEqual self (len (list (hy.read-many source))) 3)
    (for [stage ["plan" "test" "edit"]]
      (setv ctx (for-stage "project" "Locate the module's exported functions." stage {"sources" {file source}})
            ctx (if (= stage "edit") (compact ctx "sources" "edit-index") ctx)
            view (get (json.loads (. (.field ctx "sources") view)) file)
            rows (.get view "locations" []))
      (.assertIn self ["actual" 32] rows "Quoted templates must leave genuine exports discoverable.")
      (.assertIn self ["sample" 31] rows)
      (.assertEqual self (get (read ctx "sources" file 32 1) "text") "(defn actual [] 8)")
      (.assertFalse self (any (gfor [name n] rows (.startswith name "template-")))))))
