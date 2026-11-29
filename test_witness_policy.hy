(import hy unittest project_agent)
(import pathlib [Path])
(import tempfile [TemporaryDirectory])
(import unittest.mock [patch])
(import prog_eval [compile-prog read-prog])

(defn checked-form [name]
  (read-prog (.read-text (.with-name (Path __file__) name) :encoding "utf-8")))

(defclass WitnessPolicyTest [unittest.TestCase]
  (defn test_checked_witness_policy [self]
    (setv form (checked-form "witness.arti")
          retry-form (checked-form "edit-retry.arti")
          none? (fn [value] (is value None))
          prior (object) first-fresh (object) second-fresh (object)
          prior-proof (object) fresh-proof (object))
    (defn retry [attempt]
      ((compile-prog retry-form {"attempt!" attempt "none?" none?})))
    (for [[case fresh verdicts expected]
          [["prior accepted" [] [prior-proof] prior-proof]
           ["prior green, fresh red" [first-fresh] [None fresh-proof] fresh-proof]
           ["all rejected" [first-fresh second-fresh] [None None None] None]]]
      (with [(.subTest self :case case)]
        (setv pending (iter fresh)
              checks (iter (zip (+ [prior] fresh) verdicts))
              events [])
        (defn request []
          (.append events "request")
          (next pending))
        (defn check [candidate]
          (.append events "check")
          (setv [issued verdict] (next checks))
          (.assertIs self candidate issued)
          verdict)
        (setv witness (compile-prog form {"request!" request "check!" check
                                         "retry" retry "none?" none?}))
        (.assertIs self (witness prior) expected)
        (.assertEqual self events (+ ["check"] (* (len fresh) ["request" "check"]))))))

  (defn test_host_rejects_untrusted_witnesses [self]
    (for [[case body requests]
          [["forged proof" "42" 0]
           ["unissued test" "(check! \"test_forged.hy\")" 0]
           ["third request" "(do (request!) (request!) (request!))" 2]]]
      (with [(.subTest self :case case)]
        (setv test-code (+ "(import unittest) "
                           "(defclass Candidate [unittest.TestCase] "
                           "(defn test_gap [self] (.assertEqual self 0 1)))")
              replies (lfor n (range 3)
                        (hy.read f"(acceptance \"test_candidate_{n}.hy\" \"{test-code}\")")))
        (with [directory (TemporaryDirectory)
               ask (patch.object project_agent "ask" :side_effect replies)
               check (patch.object project_agent (hy.mangle "run-check")
                                   :side_effect (AssertionError "No candidate should run"))]
          (setv checkout (Path directory)
                run {:checkout checkout :report {"attempts" [] "requests" []}
                     :witness-source f"(defprog witness [prior] {body})"})
          (with [(.assertRaises self ValueError)]
            (project_agent.prove-gap! run {"goal" "Reproduce the gap"}))
          (.assertEqual self ask.call_count requests)
          (.assert_not_called check)
          (.assertEqual self (list (.iterdir checkout)) []))))))
