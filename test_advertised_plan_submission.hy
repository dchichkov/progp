(import unittest)
(import pathlib [Path])
(import tempfile [TemporaryDirectory])
(import unittest.mock [patch])
(import chat_agent [respond])
(import project_agent [choose-milestone source-of])
(import plan_submission [interface read-plan])

(defn project-choice [source]
  (defn recorded-provider [policy prompt] {"source" source "fixture" True})
  (choose-milestone {:invoke recorded-provider :confirm-tokens 100000
                     :report {"base" "generated-pin" "requests" []}} {} []))

(defn check-submission [case section copied]
  (setv inner (get section 1)
        expected (read-plan (source-of inner))
        source (source-of (if copied section inner)))
  (try
    (.assertEqual case (project-choice source) expected)
    (except [err ValueError]
      (.fail case (+ "Project planner rejected the advertised submission: " (str err)))))
  (defn provider [policy prompt] {"source" source})
  (with [tmp (TemporaryDirectory)
         start (patch "chat_coding.start_coding" :return-value "queued")]
    (setv args [(Path tmp) "plans" "one" "Delegate a repair to a fork" []])
    (try
      (.assertEqual case (respond provider #* args) "queued")
      (except [err ValueError]
        (.fail case (+ "Writable Desktop rejected the advertised submission: " (str err)))))
    (.assertEqual case (respond None #* args) "queued")
    (.assert_called_once_with start "plans" "1" "Execute the submitted Articoder plan." "subscription"
                              :event "one" :plan (source-of expected))
    (with [(.assertRaisesRegex case ValueError "read-only")]
      (respond provider (Path tmp) "reader" "one" "Delegate a change" [] :writable False))
    (.assertEqual case start.call_count 1)))

(defclass FixturePreflight [unittest.TestCase]
  (defn test_bare_plan_round_trips [self]
    (for [i [1 2]]
      (with [(.subTest self :section i)]
        (check-submission self (get interface i) False)))))

(defclass AdvertisedPlanSubmission [unittest.TestCase]
  (defn test_copy_each_advertised_reply [self]
    (for [i [1 2]]
      (with [(.subTest self :section i)]
        (check-submission self (get interface i) True))))

  (defn test_labels_do_not_relax_plan_checks [self]
    (for [i [1 2]]
      (setv source (source-of (get interface i)))
      (for [bad [(.replace source "test_feature" "../test_feature") (+ source " " source)]]
        (with [(.subTest self :submission bad)]
          (with [(.assertRaises self ValueError)] (read-plan bad)))))))