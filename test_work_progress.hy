(import unittest)
(import work)

(defclass TestWorkProgress [unittest.TestCase]
  (defn test-progress [self]
    (setv query '(progress)
          actor "coder@progp.test"
          contract "Supervisors can call (progress) through shared work-query recognition and observe."
          repo {:report {"identity" actor
                         "goal" {:contract contract :hidden-tests "private acceptance cases"}
                         "status" "passed" "step" "confirm"
                         "requests" [{"response" "private model text"}]}})
    (.assertTrue self (work.is-work-query query) "The shared work-query recognizer must accept (progress).")
    (.assertEqual self (work.observe query repo)
      (hy.as-model `(progress (actor ~actor) (goal ~contract) (status "passed") (step "confirm"))))
    (.assertEqual self
      (work.observe query repo :goal {:contract "Append the new query without reordering existing queries."
                                     :hidden-tests "private override cases"}
                                :step "acceptance")
      (hy.as-model `(progress (actor ~actor) (goal "Append the new query without reordering existing queries.")
                 (status "passed") (step "acceptance"))))
    (.assertEqual self (work.observe query {})
      '(progress (actor None) (goal None) (status None) (step None)))))

  (defn test-child-progress-is-public-and-bounded-to-the-parent [self]
    (setv child {"identity" "worker@progp.test" "goal" "Check delivery" "status" "running" "step" "edit"
                 "report" "/private/child.json" "evidence" "PRIVATE MAIL"}
          repo {:report {"identity" "lead@progp.test" "goal" "Ship" "status" "running" "step" "delegate" "children" [child]}})
    (.assertEqual self (work.observe '(progress) repo)
      '(progress (actor "lead@progp.test") (goal "Ship") (status "running") (step "delegate")
         (child (actor "worker@progp.test") (goal "Check delivery") (status "running") (step "edit")))))
