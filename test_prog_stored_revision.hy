(import operator os tempfile unittest)
(import contextlib [closing])
(import prog_store [Space])
(import releases [open-store])

(defn pinned-caller [ident]
  (.format "(defprog pinned [x] (let [score (stored-revision \"{}\")] (score x)))" ident))

(defclass StoredRevisionTests [unittest.TestCase]
  (defn test_exact_pins_survive_activation_and_reopen [self]
    (with [directory (tempfile.TemporaryDirectory)]
      (setv path (os.path.join directory "revisions.sqlite3")
            caps {"+" operator.add})
      (with [db (closing (open-store path))]
        (setv space (Space db caps)
              original (.commit space "(defprog score [x] (+ x 10))")
              successor (.commit space "(defprog score [x] (+ x 20))" original)
              legacy (.commit space "(defprog legacy [x] (+ x 1))"))
        (.authorize space "live" "score" "score-step"
          (fn [rev] (= (- (rev 6) (rev 5)) 1)))
        (.assertEqual self (.activate space "live" original None) original.id)
        (try
          (setv old-caller (.commit space (pinned-caller original.id))
                new-caller (.commit space (pinned-caller successor.id)))
          (except [err Exception]
            (.fail self (.format "Stored callers must accept literal revision pins: {}" err))))
        (with [(.assertRaises self #(ValueError KeyError))]
          (.commit space (pinned-caller (* "0" 64))))
        (.assertEqual self (.activate space "live" successor original.id) successor.id))
      (with [db (closing (open-store path))]
        (setv space (Space db caps)
              active (.active space "live" "score"))
        (.assertIsNotNone self active)
        (.assertEqual self active.id successor.id)
        (try
          (setv old-caller (.load space old-caller.id)
                new-caller (.load space new-caller.id))
          (except [err Exception]
            (.fail self (.format "Stored callers must reload their exact revision pins: {}" err))))
        (setv legacy (.load space legacy.id)))
      (.assertTrue self (callable old-caller))
      (.assertTrue self (callable new-caller))
      (.assertEqual self (old-caller 5) 15)
      (.assertEqual self (new-caller 5) 25)
      (.assertEqual self (legacy 5) 6)))

  (defn test_ordinary_bindings_keep_their_meaning [self]
    (with [db (closing (open-store ":memory:"))]
      (setv lexical-space (Space db {"+" operator.add})
            capability-space (Space db {"stored-revision" operator.neg})
            lexical (.commit lexical-space "(defprog lexical [x] (let [stored-revision (fn [n] (+ n 3))] (stored-revision x)))")
            capability (.commit capability-space "(defprog capability [x] (stored-revision x))")
            lexical (.load lexical-space lexical.id)
            capability (.load capability-space capability.id)))
    (.assertEqual self (lexical 5) 8)
    (.assertEqual self (capability 5) -5)))
