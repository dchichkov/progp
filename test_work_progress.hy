(import unittest)
(import work)

(defclass TestWorkProgress [unittest.TestCase]
  (defn test-progress [self]
    (setv query '(progress)
          actor "coder-46995067f4004435aadb3a5470aab841@progp.test"
          contract "Supervisors can call (progress) through shared work-query recognition and observe."
          repo {:report {"actor" actor
                         "goal" {:contract contract :hidden-tests "private acceptance cases"}
                         "status" "passed" "step" "confirm"
                         "requests" [{"response" "private model text"}]}})
    (.assertTrue self (work.is-work-query query) "The shared work-query recognizer must accept (progress).")
    (.assertEqual self (list work.queries) (list '((todo) (guidelines) (plan) (step) (goal) (budget) (cost) (progress))))
    (.assertEqual self (work.observe query repo)
      `(progress (actor ~actor) (goal ~contract) (status "passed") (step "confirm")))
    (.assertEqual self
      (work.observe query repo :goal {:contract "Append the new query without reordering existing queries."
                                     :hidden-tests "private override cases"}
                                :step "acceptance")
      `(progress (actor ~actor) (goal "Append the new query without reordering existing queries.")
                 (status "passed") (step "acceptance")))
    (.assertEqual self (work.observe query {})
      `(progress (actor ~None) (goal ~None) (status ~None) (step ~None)))))
