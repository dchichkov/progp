(import unittest)
(import programs [read-revision])

(defclass RevisionSourceLimit [unittest.TestCase]
  (defn test_inclusive_source_limit_in_both_grammars [self]
    (for [[source lifecycle] [["(min x x)" False] ["(let [y x] y)" True]]]
      (setv params '[x] expected (get (read-revision source params lifecycle) :form))
      (for [size [513 4097 65536]]
        (with [(.subTest self :size size :lifecycle lifecycle)]
          (setv result (read-revision (.ljust source size) params lifecycle))
          (.assertFalse self (in :error result))
          (.assertEqual self (get result :form) expected)))
      (setv oversized (read-revision (.ljust source 65537) params lifecycle))
      (.assertRegex self (get oversized :error) "65,?536")))

  (defn test_bare_symbol_revision [self]
    (setv source 'middle result (read-revision source '[left middle right] True))
    (.assertEqual self (get result :form) source)
    (.assertIs self (get result :source) source))

  (defn test_restricted_revision_syntax [self]
    (for [[source lifecycle] [["(min x 1)" False] ["(let [y x] y)" False]
                              ["(min x other)" False] ["x x" False]
                              [(+ "(do " (* "(min x x) " 32) ")") True]]]
      (with [(.subTest self :source source)]
        (.assertTrue self (in :error (read-revision source '[x] lifecycle)))))))
