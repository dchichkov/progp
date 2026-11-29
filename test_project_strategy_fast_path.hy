(import unittest)
(import operator [contains eq])
(import pathlib [Path])
(import hy.models [Expression List String Symbol])
(import prog_eval [compile-prog read-prog read-form])
(import prog_library [milestone-bindings])

(defclass TestCheckedProjectStrategy [unittest.TestCase]
  (defn test_fast_path_preserves_checks_and_review [self]
    (setv policy (.with-name (Path __file__) "project-strategy.arti")
          form (read-prog (.read-text policy :encoding "utf-8"))
          recurring "Bound the reading to the inclusive range from zero to ten."
          tracked ["project-strategy.arti" "value.hy"])
    (for [[intent files fast] [[recurring tracked True]
                              ["Add a command-line reading." tracked False]
                              [(+ recurring " ") tracked False]
                              [recurring ["project-strategy.arti"] False]]
          submitted [False True]]
      (with [(.subTest self :goal intent :files files :submitted submitted)]
        (setv trace [] verified-patch (object) submitted-patch (object))
        (defn traced [name [result None]]
          (fn [#* args]
            (.append trace #(name args))
            result))
        (setv develop (compile-prog form
          {#** (milestone-bindings) "goal" (fn [] intent)
           "=" eq
           "contains?" contains
           "baseline!" (traced "baseline!")
           "select!" (traced "select!")
           "submitted-plan?" (traced "submitted-plan?" submitted)
           "execute-plan" (traced "execute-plan" submitted-patch)
           "prove-gap!" (traced "prove-gap!")
           "verified-patch!" (traced "verified-patch!" verified-patch)
           "review!" (traced "review!")}))
        (develop files)
        (.assertEqual self (lfor event trace (get event 0))
          (if submitted
            ["baseline!" "select!" "submitted-plan?" "execute-plan" "review!"]
            ["baseline!" "select!" "submitted-plan?" "prove-gap!" "verified-patch!" "review!"]))
        (.assertEqual self (get trace 0 1) #(files))
        (.assertEqual self (get trace -1 1)
          #((if submitted submitted-patch verified-patch)))
        (setv selection (get trace 1 1))
        (if fast
          (do
            (.assertEqual self (len selection) 1
              "The exact recurring goal with value.hy tracked must supply a milestone to select! instead of asking the planner.")
            (setv proposed (get selection 0))
            (.assertIsInstance self proposed Expression)
            (.assertEqual self (len proposed) 4)
            (.assertEqual self (get proposed 0) (Symbol "milestone"))
            (.assertEqual self (get proposed 2) (List [(String "value.hy")]))
            (for [index [1 3]]
              (.assertIsInstance self (get proposed index) String)
              (.assertTrue self (.strip (str (get proposed index))))))
          (.assertEqual self selection #()
            "An unseen goal or a missing value.hy must ask the planner with a zero-argument select!."))))))

(defclass RecallTest [unittest.TestCase]
  (defn test_recall_uses_the_supplied_catalog [self]
    (setv recall (get (milestone-bindings) "recall")
          entries (read-form #[catalog[[["Sort names" (milestone "Sort names" ["names.hy" "text.hy"] "Review order.")]
                                        ["Sort names" (milestone "Sort a single file" ["names.hy"] "Review.")]]]catalog]))
    (.assertEqual self (recall "Sort names" ["names.hy" "text.hy"] entries) (get entries 0 1))
    (.assertEqual self (recall "Sort names" ["names.hy"] entries) (get entries 1 1))
    (.assertIsNone self (recall "Sort names" ["other.hy"] entries))
    (.assertIsNone self (recall "Different goal" ["names.hy" "text.hy"] entries))))
