(import unittest project_agent project_witness)
(import pathlib [Path])
(import tempfile [TemporaryDirectory])
(import unittest.mock [patch])
(import project_fixture [check-fixture])

(setv behavior "(import unittest)
(import pathlib [Path])
(defclass Behavior [unittest.TestCase]
  (defn test_review_exists [self]
    (.assertTrue self (.is-file (Path \"REVIEW.md\")) \"The review has not been written.\")))
"
      decorated "(defn identity [cls] cls)
(defclass [identity] FixturePreflight [unittest.TestCase] None)
"
      quoted "(setv example \"(defclass [identity] FixturePreflight [unittest.TestCase] None)\")
"
      plain "(defclass FixturePreflight [unittest.TestCase]
  (defn test_guidelines_exist [self]
    (.assertTrue self (.is-file (Path \"GUIDELINES.md\")))))
")

(defclass DecoratedFixturePreflight [unittest.TestCase]
  (defn test_empty_decorated_setup_retries_but_quoted_text_does_not [self]
    (.assertTrue self (hasattr project_witness "prove_witness"))
    (setv guidelines (.read-text (.with-name (Path project_agent.__file__) "GUIDELINES.md") :encoding "utf-8"))
    (for [[declared setup] [[True decorated] [False quoted]]]
      (with [case (.subTest self :declared declared)]
        (with [tmp (TemporaryDirectory)]
          (setv root (Path tmp) report {}
                replies (iter [["test_first_review.hy" (+ behavior setup)]
                               ["test_retry_review.hy" (+ behavior plain)]])
                expected (if declared "test_retry_review.hy" "test_first_review.hy"))
          (.write-text (/ root "GUIDELINES.md") guidelines :encoding "utf-8")
          (with [checker (patch "project_agent.check_project" :side-effect check-fixture)]
            (setv gap (project_witness.prove-witness
                        {:checkout root :report report} {"goal" "Write a review using the project guidelines."}
                        (fn [feedback] (next replies))
                        (fn [selector] (project_agent.check-project root [selector])))))
          (.assertEqual self (get gap 0) expected
            "An empty decorated setup must trigger a retry; class-like text must not.")
          (.assertEqual self (lfor call checker.call_args_list (get call.args 1))
            (if declared
              [["test_first_review.FixturePreflight"] ["test_retry_review.FixturePreflight"] ["test_retry_review"]]
              [["test_first_review"]]))
          (.assertEqual self (lfor entry (get (get report "witness") "attempts") (get entry "status"))
            (if declared ["preflight-failed" "red"] ["red"]))
          (.assertIn self "The review has not been written." (get (get report "red") "log")))))))
