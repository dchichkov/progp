(import json unittest)
(import pathlib [Path])
(import coder_context [compact for-stage read])

(defn selection [name source stage]
  (setv ctx (for-stage "project" "Inspect the declarations." stage {"sources" {name source}})
        ctx (if (= stage "edit") (compact ctx "sources" "edit-index") ctx))
  [ctx (get (json.loads (. (.field ctx "sources") view)) name)])

(defclass CompactCoordinates [unittest.TestCase]
  (defn test_coordinate_reads_match_pinned_public_functions_and_methods [self]
    (for [[file names] [["prog_eval.hy" ["start" "compile-prog"]]
                        ["prog_store.hy" ["commit" "load" "operations"]]
                        ["run_budget.hy" ["reserve" "settle"]]]]
      (setv source (.read-text (.with-name (Path __file__) file)))
      (for [stage ["plan" "test" "edit"]]
        (setv [ctx view] (selection file source stage)
              coordinates (.get view "locations" []))
        (.assertLess self (len (json.dumps view)) (// (len source) 2))
        (for [name names]
          (setv prefix (+ "(defn " name " [")
                [number exact] (next (gfor [n line] (enumerate (.splitlines source) 1)
                                       :if (.startswith (.lstrip line) prefix) [n line])))
          (.assertIn self [name number] coordinates
                     (.format "Missing pinned public coordinate for {} in {} during {}." name file stage))
          (.assertEqual self (get (read ctx "sources" file number 1) "text") exact)))))
  (defn test_thirty_original_test_signatures_are_still_visible_in_source_order [self]
    (setv legacy (+ [(+ "    (defn long-entry [" (* "x" 295) "] x)")]
                    (lfor i (range 34) (.format "  (defn nested-{} [x] x)" i)))
          source (+ "(defmacro leading [x] x)\n" (.join "\n" legacy) "\n" (* "; filler\n" 800))
          [_ view] (selection "dense.hy" source "test"))
    (.assertEqual self (get view "definitions")
                  (lfor line (cut legacy 0 30) (cut line 0 240)))))
