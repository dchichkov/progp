(import hy operator unittest)
(import hy.models [Expression List])
(import prog_eval [compile-prog read-prog])
(import prog_store [Space])
(import releases [open-store])

(defclass ProgSourceReader [unittest.TestCase]
  (defn test_nested_forms_keep_hy_source_spans [self]
    (setv source "(defprog inspect [x]\n  [x '([1 \"a;λ\"] 'tail) ; unused [\n   (fn [v] v)])"
          expected (next (iter (hy.read-many source)))
          actual (read-prog source))
    (defn positions [node]
      [node.start-line node.start-column node.end-line node.end-column
       (hasattr node "reader")
       (if (isinstance node #(Expression List)) (list (map positions node)) [])])
    (.assertEqual self actual expected)
    (.assertEqual self (positions actual) (positions expected)))

  (defn test_direct_and_stored_source_agree [self]
    (setv db (open-store ":memory:"))
    (.addCleanup self db.close)
    (setv caps {"+" operator.add}
          space (Space db caps)
          plain "(defprog inc [x] (+ x 1))"
          canonical (.commit space (read-prog plain)))
    (for [source [plain "  ; increment\n(defprog inc [x]\n  (+ x 1))   \n"]]
      (setv form (read-prog source)
            direct (compile-prog form caps)
            rev (.commit space source)
            loaded (.load space rev.id))
      (.assertEqual self rev.id canonical.id)
      (.assertEqual self loaded.id canonical.id)
      (.assertEqual self rev.form form)
      (.assertEqual self loaded.form form)
      (.assertEqual self (direct 41) 42)
      (.assertEqual self (rev 41) (direct 41))
      (.assertEqual self (loaded 41) (direct 41)))
    ;; One character over the 65,536-character limit, without changing the form.
    (setv padded (+ plain (* " " (- 65537 (len plain)))))
    (with [(.assertRaises self ValueError)]
      (read-prog padded))
    (with [(.assertRaises self ValueError)]
      (.commit space padded))))
