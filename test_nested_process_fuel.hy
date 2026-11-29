(import unittest)
(import hy)
(import operator [add])
(import proc)
(import prog_eval [Need compile-prog read-prog])
(import test_proc [proc-api request-id snapshot])


(defclass NestedProcessFuelTests [unittest.TestCase]
  (defn test_forwarded_child_spends_the_enclosing_instruction_allowance [self]
    (setv [launch observe reply! _] (proc-api self)
          await-name (hy.mangle "await-result"))
    (self.assertTrue (hasattr proc await-name) "proc must expose await-result")
    (setv await-child (getattr proc await-name)
          small 14)

    (defn child-program [fuel openings]
      (defn opening [value]
        (.append openings value)
        (Need "open" value))
      (compile-prog
        (read-prog "(defprog child [] (add (opening 4) (add 5 6)))")
        {"add" add "opening" opening} fuel))

    (defn parent-program [fuel]
      (compile-prog
        (read-prog "(defprog parent [get-child] (add 10 (await-child (get-child))))")
        {"add" add "await-child" await-child} fuel))

    (defn answer-opening [process]
      (setv waiting (snapshot self observe process "waiting")
            ident (request-id self waiting "open" #(4)))
      (reply! process ident 7)
      process)

    (setv root-openings []
          child (answer-opening (launch (child-program small root-openings) [])))
    (self.assertEqual (.get (snapshot self observe child "done") "result") 18)
    ;; Await the real, already completed child without running it inside the parent.
    (setv parent (launch (parent-program small) [(fn [] child)]))
    (self.assertEqual (.get (snapshot self observe parent "done") "result") 28)
    (self.assertEqual root-openings [4])

    (defn compose [fuel]
      (setv openings []
            child-code (child-program fuel openings)
            parent (launch (parent-program fuel) [(fn [] (launch child-code []))]))
      (self.assertEqual openings [4])
      (answer-opening parent)
      (self.assertEqual openings [4] "Replying must not repeat the opening effect")
      parent)

    (setv funded (snapshot self observe (compose 32) "done"))
    (self.assertEqual (.get funded "result") 28)

    ;; Fourteen instructions cover either phase of the child plus the parent,
    ;; but not both phases. The forwarded request must be reached before failure.
    (setv bounded (snapshot self observe (compose small) "failed"))
    (self.assertIn "Program evaluation fuel exhausted" (.get bounded "error" ""))))
