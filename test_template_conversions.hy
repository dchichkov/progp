(import hy sys unittest)
(import pathlib [Path])
(.insert sys.path 0 (str (/ (Path.cwd) "abstract")))
(import mail)

(defn beside-field [term]
  (hy.read (+ "[" term " f\"{s !r}\"]")))

(defn inside-field [term]
  (hy.read (+ "f\"{" term " !r}\"")))

(defn review [conversion]
  (hy.read (+ "(review f\"{s !r}\" f\"{s " conversion "}\")")))

(defn render [form]
  (hy.eval form {"s" "x"}))

(defclass FixturePreflight [unittest.TestCase]
  (defn test_parsed_fields [self]
    (.assertEqual self (get (beside-field "(? step)") 0) '(? step))
    (.assertEqual self (get (inside-field "(? step)") 0 0) '(? step))
    (.assertEqual self (render (beside-field "0")) [0 "'x'"])
    (.assertEqual self (render (inside-field "s")) "'x'")
    (setv pair (review "!s"))
    (.assertEqual self [(render (get pair 1)) (render (get pair 2))] ["'x'" "x"])))

(defclass TemplateConversions [unittest.TestCase]
  (defn test_fill_beside_field [self]
    (.assertTrue self (callable (getattr mail "fill_template" None)) "Missing mail.fill_template")
    (setv template (beside-field "(? step)")
          filled (mail.fill-template template {'step (hy.read "0")}))
    (.assertEqual self (render filled) [0 "'x'"])
    (.assertIs self (get filled 1) (get template 1)))

  (defn test_fill_inside_field [self]
    (.assertTrue self (callable (getattr mail "fill_template" None)) "Missing mail.fill_template")
    (setv filled (mail.fill-template (inside-field "(? step)") {'step 's}))
    (.assertEqual self (render filled) "'x'"))

  (defn test_repeated_capture_compares_conversion [self]
    (.assertTrue self (callable (getattr mail "match_template" None)) "Missing mail.match_template")
    (setv pattern '(review (? item) (? item))
          same (review "!r"))
    (.assertEqual self (mail.match-template pattern same) {'item (get same 1)})
    (.assertIsNone self (mail.match-template pattern (review "!s")))))

(when (= __name__ "__main__") (unittest.main))