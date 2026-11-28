(import unittest)
(import pathlib [Path])
(import tempfile [TemporaryDirectory])
(import project_forms [edits read-response])
(import prog_eval [read-prog])
(import prog_store [Space])
(import releases [open-store])
(import operator)

(defclass ProgEdits [unittest.TestCase]
  (defn test-git-and-stored-revision-use-the-same-guarded-subtree [self]
    (with [scratch (TemporaryDirectory)]
      (setv root (.resolve (Path scratch)) path (/ root "sum.arti")
            source "(defprog sum [x]\n  ; café and a second x\n  (+ x x))\n" selected {"sum.arti" source}
            db (open-store ":memory:") space (Space db {"+" operator.add}))
      (.addCleanup self db.close)
      (.write-text path source)
      (setv original (.commit space (read-prog source))
            revision (.edit space original [3 2] 'x '1)
            change (read-response "(edits (edit-form \"sum.arti\" [3 2] x 1))" :agents True :project-edits True)
            patched (get (edits change root selected "") "sum.arti"))
      (.assertEqual self patched (.replace source "(+ x x)" "(+ x 1)"))
      (.assertEqual self revision.form (read-prog patched))
      (.assertEqual self (original 5) 10)
      (.assertEqual self (revision 5) 6)
      (with [(.assertRaises self ValueError)]
        (edits '(edits (edit-form "sum.arti" [3 2] 2 1)) root selected ""))
      (.write-text path "(defprog sum [x] (+ x 3))")
      (with [(.assertRaises self ValueError)] (edits change root selected "")))))
