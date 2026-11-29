(import unittest)
(import unittest.mock [patch])
(import test_project_need [check-fixture])
(import contextvars [ContextVar])
(import operator [getitem lt])
(import pathlib [Path])
(import tempfile [TemporaryDirectory])
(import types [SimpleNamespace])
(import git_publish [git])
(import prog_eval [compile-prog read-prog])
(import project_agent :as project-agent)
(import project_fixture [replay])

(defclass TestReviewPolicy [unittest.TestCase]
  (defn test_review_can_decline_a_verified_patch_without_a_strategy_bypass [self]
    ;; The fixture child runs real unittest in the existing CI isolation.
    (setv ci (patch "project_agent.check_project" :side_effect check-fixture))
    (.start ci)
    (.addCleanup self ci.stop)
    (setv policy-slot (getattr project-agent "review_policy" None))
    (.assertIsInstance self policy-slot ContextVar
      "The project coder must expose an operator-controlled review-policy ContextVar.")
    (setv minimum-score (compile-prog
      (read-prog "(defprog minimum-score [candidate review] (< 5 (get review \"score\")))")
      {"<" lt "get" getitem})
      low '(review "The change sets the default to one but leaves it as a bare literal." 2)
      high '(review "Setting the default directly avoids adding configuration for one value." 8)
      legacy "(review! (verified-patch!))"
      discard "(let [patch (verified-patch!)] (do (review! patch) patch))")
    (with [scratch (TemporaryDirectory)]
      (setv scratch (Path scratch) root (/ scratch "repo"))
      (.mkdir root)
      (git root "init" "-q")
      (.write-text (/ root "GUIDELINES.md")
        "Judge the elegance shown in the finished work.\n\n1. What does the work aim to do for its audience, and how well does it succeed?\n2. Simplify one detail in your mind. What is gained or lost? Credit complexity for what it makes possible.\n3. If the maker were unknown and the style out of fashion, what would still hold up?\n\nReturn one sentence grounded in a specific detail, followed by a score from 1 to 10.\n")
      (.write-text (/ root "value.hy") "(setv value 0)\n")
      (.write-text (/ root "test_base.hy")
        "(import unittest)\n(import value [value])\n(defclass TestBase [unittest.TestCase]\n  (defn test_default_is_an_integer [self] (.assertIsInstance self value int)))\n")
      (git root "add" ".")
      (git root "-c" "user.name=Test" "-c" "user.email=test@example.test" "commit" "-qm" "Seed fixture")
      (setv base (git root "rev-parse" "HEAD"))
      (for [[branch review decision body publishes]
            [["advisory-low" low None None True]
             ["checked-low" low minimum-score None False]
             ["legacy-high" high minimum-score legacy True]
             ["discarded-decision" low minimum-score discard False]]]
        (with [(.subTest self :branch branch)]
          (setv invoke (replay
            '(milestone "Set the default to one." ["value.hy"] "The default equals one.")
            '(acceptance "test_default_one.hy" "(import unittest)\n(import value [value])\n(defclass TestDefault [unittest.TestCase]\n  (defn test_default_is_one [self] (.assertEqual self value 1)))\n")
            '(edits (replace "value.hy" "value 0" "value 1"))
            review)
            route (when body (fn [] (SimpleNamespace :id branch
              :source (+ "(defprog develop [files] (baseline! files) (select!) (prove-gap!) " body ")"))))
            strategy-token (.set project-agent.strategy-route route)
            policy-token (.set policy-slot decision))
          (try
            (setv result (project-agent.experiment root base ["GUIDELINES.md"]
              "Set the default to one." invoke (/ scratch branch) :branch branch))
            (finally
              (.reset policy-slot policy-token)
              (.reset project-agent.strategy-route strategy-token)))
          (.assertEqual self (.get result "review")
            {"sentence" (str (get review 1)) "score" (int (get review 2))}
            (repr result))
          (.assertEqual self (bool (git root "branch" "--list" branch)) publishes (repr result))
          (when publishes
            (.assertEqual self (.strip (git root "show" (+ branch ":value.hy")))
              "(setv value 1)")))))))
