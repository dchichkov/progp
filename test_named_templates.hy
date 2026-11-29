(import sys unittest)
(import pathlib [Path])
(.insert sys.path 0 (str (/ (Path.cwd) "abstract")))
(import mail)
(import self_edit [writer])

(setv writer-template '(fn (? args) (shift form (? step)))
      review-template '(review-request (revision (? rev))))

(defn review-delivery []
  (setv board (mail.mailbox '(topic "patches@progp.test" review))
        ordinary (mail.where board '(review-request (revision _)))
        literal (mail.where board review-template))
  (with [reviews (mail.subscribe! ordinary) exact (mail.subscribe! literal)]
    (for [body ['(review-request (revision "a"))
                '(review-request (revision "a" "b"))
                review-template]]
      (mail.send! board "coder" body))
    [(lfor notice (get reviews :notices) (get notice -1))
     (lfor notice (get exact :notices) (get notice -1))]))

(defclass FixturePreflight [unittest.TestCase]
  (defn test_writer_and_board [self]
    (.assertEqual self writer '(fn [form gap] (shift form (min gap 1))))
    (.assertEqual self (review-delivery)
                  [['(review-request (revision "a")) review-template]
                   [review-template]])))

(defclass NamedTemplates [unittest.TestCase]
  (defn setUp [self]
    (for [name ["match_template" "fill_template"]]
      (.assertTrue self (callable (getattr mail name None)) (+ "Missing mail." name))))

  (defn test_review_and_revise [self]
    (setv [reviews exact] (review-delivery))
    (.assertEqual self reviews ['(review-request (revision "a")) review-template])
    (.assertEqual self exact [review-template])
    (.assertEqual self (mail.match-template review-template (get reviews 0)) {'rev '"a"})
    (setv bindings (mail.match-template writer-template writer))
    (.assertEqual self bindings {'args '[form gap] 'step '(min gap 1)})
    (.assertIs self (type (get bindings 'args)) (type '[]))
    (.assertIs self (type (get bindings 'step)) (type '()))
    (setv (get bindings 'step) '(min gap 2)
          revised (mail.fill-template writer-template bindings))
    (.assertEqual self revised '(fn [form gap] (shift form (min gap 2))))
    (.assertEqual self writer '(fn [form gap] (shift form (min gap 1)))))

  (defn test_structural_agreement [self]
    (setv twice '(review (? item) (? item)))
    (.assertEqual self (mail.match-template twice '(review (+ 1 2) (+ 1 2)))
                  {'item '(+ 1 2)})
    (for [other ['(review (+ 1 2) [+ 1 2]) '(review x "x") '(review _ x)]]
      (.assertIsNone self (mail.match-template twice other)))
    (.assertEqual self (mail.match-template '(revision _) '(revision "a")) {})
    (.assertIsNone self (mail.match-template '(revision _) '[revision "a"])))

  (defn test_fill_requires_agreement [self]
    (setv twice '(review (? rev) (? rev)))
    (.assertEqual self (mail.fill-template twice {'rev '"a"}) '(review "a" "a"))
    (with [(.assertRaises self (tuple [KeyError ValueError]))]
      (mail.fill-template twice {}))
    ;; A dict would discard the first assignment before the filler saw it.
    (with [(.assertRaises self ValueError)]
      (mail.fill-template twice [['rev '"a"] ['rev '"b"]]))))

(when (= __name__ "__main__") (unittest.main))