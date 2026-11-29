(import unittest)
(import pathlib [Path])
(import tempfile [TemporaryDirectory])
(import project_fixture [check-fixture])
(import project_witness [prove-witness])

(defclass WrappedSetup [unittest.TestCase]
  (defn test_a_sequence_can_declare_the_setup_class [self]
    (with [directory (TemporaryDirectory)]
      (setv root (Path directory) name "test_meter.hy" report {}
            source "(import unittest)\n(setv seen [])\n(defclass Behavior [unittest.TestCase]\n  (defn test-measure [self] (.append seen 3) (.assertEqual self 3 5 \"reading mismatch\")))\n(do (do (defclass FixturePreflight [unittest.TestCase]\n  (defn test-empty [self] (.assertEqual self seen [] \"fixture not empty\")))))\n"
            fixed (.replace source "(.append seen 3) " "")
            attempts []
            replies (iter [source fixed]))
      (defn propose [feedback]
        (.append attempts feedback)
        [name (next replies)])
      (setv gap (prove-witness {:checkout root :report report} {"goal" "Read a simulated meter."}
                  propose (fn [selector] (check-fixture root [selector]))))
      (.assertEqual self (len attempts) 2 "A module sequence must preserve the fixture declaration.")
      (for [trial (get report "witness" "attempts")]
        (.assertTrue self (get trial "preflight" "passed"))
        (.assertEqual self (get trial "preflight" "tests") 1))
      (.assertEqual self (.read-text (/ root name)) fixed)
      (.assertEqual self (get gap 0) name)
      (.assertEqual self (get report "red" "tests") 2)
      (.assertIn self "reading mismatch" (get report "red" "log")))))
