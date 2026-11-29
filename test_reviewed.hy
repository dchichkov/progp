(import unittest)
(import prog_eval [Need Suspension compile-prog read-prog start])
(import prog_library [library root])

(defclass ReviewedTests [unittest.TestCase]
  (defn test_interleaved_reviews_return_their_policy_results [self]
    (self.assertTrue (.is-file (/ root "reviewed.arti"))
      "The checked library must ship reviewed.arti")
    (setv reviewed (library "reviewed")
          first-candidate (read-prog "(defprog first-edit [x] x)")
          second-candidate (read-prog "(defprog second-edit [x] x)")
          alternative (read-prog "(defprog keep-base [x] x)")
          events [])

    (defn trial [candidate]
      (.append events #("open" candidate))
      (Need "trial" candidate))

    (defn record-review [candidate reply]
      (.append events #("review" candidate reply))
      #("evidence" reply))

    (defn approval [candidate evidence]
      (.append events #("decide" candidate evidence))
      (Need "approval" candidate evidence))

    (setv reviewer (compile-prog
          (read-prog "(defprog reviewer [candidate] (let [reply (trial candidate)] (record-review candidate reply)))")
          {"trial" trial "record-review" record-review})
          policy (compile-prog
          (read-prog "(defprog policy [candidate evidence] (if (approval candidate evidence) candidate alternative))")
          {"approval" approval "alternative" alternative}))

    (setv first-trial (start reviewed first-candidate reviewer policy))
    (self.assertIsInstance first-trial Suspension)
    (self.assertEqual events [#("open" first-candidate)])

    (setv second-trial (start reviewed second-candidate reviewer policy))
    (self.assertIsInstance second-trial Suspension)
    (setv second-decision (.resume second-trial "second report"))
    (self.assertIsInstance second-decision Suspension)
    (self.assertIs (.resume second-decision False) alternative)

    (setv first-decision (.resume first-trial "first report"))
    (self.assertIsInstance first-decision Suspension)
    (self.assertIs (.resume first-decision True) first-candidate)
    (self.assertEqual events
      [#("open" first-candidate)
       #("open" second-candidate)
       #("review" second-candidate "second report")
       #("decide" second-candidate #("evidence" "second report"))
       #("review" first-candidate "first report")
       #("decide" first-candidate #("evidence" "first report"))])
    (self.assertIs (get (get events 4) 1) first-candidate)))
