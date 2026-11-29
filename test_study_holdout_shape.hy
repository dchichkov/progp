(import json)
(import copy [deepcopy])
(import test_study_review :as witness)

(defn setUpModule []
  (witness.setUpModule))

(defclass ReportCase [witness.BoardCase]
  (defn setUp [self]
    (.setUp (super))
    (setv self.path witness.report-path)
    (.addCleanup self self.path.write_bytes (.read-bytes self.path)))

  (defn write-cell [self fields]
    (setv report (deepcopy self.report))
    (.update (get report "trials" 0) fields)
    (.write-text self.path (json.dumps report) :encoding "utf-8")))

(defclass FixturePreflight [ReportCase]
  (defn test_completed_cell_and_authorized_delivery [self]
    (setv rows (get self.report "trials"))
    (.assertEqual self (len rows) 8)
    (.assertIsInstance self (get rows 0 "holdout") dict)
    (self.write-cell {})
    (self.publish)
    (self.check-summary)
    (.assertEqual self (len (self.notices "control-turn")) 1)))

(defclass HoldoutShape [ReportCase]
  (defn check-repair [self malformed correction]
    (self.publisher)
    ;; Keep the expected tally independent of how missing evidence is encoded.
    (.pop (get self.report "trials" 0) "holdout")
    (self.write-cell {"holdout" malformed})
    (setv rejection None)
    (try (self.publish)
         (except [exc Exception] (setv rejection exc)))
    (.assertIsInstance self rejection ValueError)
    (.assertEqual self (self.posts) [])
    (.assertEqual self (len (self.notices "rejected-turn")) 0)
    (self.write-cell correction)
    (self.publish)
    (self.publish)
    (self.check-summary)
    (.assertEqual self (len (self.notices "corrected-turn")) 1))

  (defn test_empty_list_then_omitted [self]
    (self.check-repair [] {}))

  (defn test_string_then_null [self]
    (self.check-repair "not a holdout record" {"holdout" None})))
