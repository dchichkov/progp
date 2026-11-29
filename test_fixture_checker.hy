(import unittest project_fixture)
(import pathlib [Path])
(import tempfile [TemporaryDirectory])

(defclass FixtureChecker [unittest.TestCase]
  (defn test-nested-unittest-results [self]
    (.assertTrue self (hasattr project_fixture "check_fixture")
      "Nested project fixtures need an opt-in checker that runs real tests without starting another sandbox.")
    (setv checker project_fixture.check_fixture)
    (.assertTrue self (callable checker))
    (with [folder (TemporaryDirectory)]
      (setv checkout (Path folder))
      (.write-text (/ checkout "test_inner_green.hy") "(import unittest)
(defclass Green [unittest.TestCase]
  (defn test-add [self] (.assertEqual self (+ 2 3) 5))
  (defn test-count [self] (.assertEqual self (len [2 3]) 2)))
" :encoding "utf-8")
      (.write-text (/ checkout "test_inner_red.hy") "(import unittest)
(defclass Red [unittest.TestCase]
  (defn test-assertion [self] (.assertEqual self (+ 2 3) 6 \"fixture assertion witness\")))
" :encoding "utf-8")
      (.write-text (/ checkout "test_inner_error.hy") "(import unittest)
(defclass Broken [unittest.TestCase]
  (defn test-error [self] (raise (RuntimeError \"fixture error witness\"))))
" :encoding "utf-8")
      (for [[modules cases passed failed diagnostic]
            [[["test_inner_green"] 2 True False None]
             [["test_inner_green" "test_inner_red"] 3 False True "AssertionError: 5 != 6 : fixture assertion witness"]
             [["test_inner_green" "test_inner_error"] 3 False False "RuntimeError: fixture error witness"]]]
        (with [(.subTest self :modules modules)]
          (setv result (checker checkout modules))
          (.assertEqual self (.get result "tests") cases)
          (.assertIs self (.get result "passed") passed)
          (.assertIs self (.get result "failed") failed)
          (when diagnostic
            (.assertIn self diagnostic (.get result "log" ""))))))))
