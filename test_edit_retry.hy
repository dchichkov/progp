(import unittest)
(import pathlib [Path])
(import prog_eval [compile-prog read-prog])

(defclass EditRetryTest [unittest.TestCase]
  (defn test_checked_retry_policy [self]
    (setv source (.with-name (Path __file__) "edit-retry.arti"))
    (.assertTrue self (.is-file source) "Missing checked edit-retry.arti policy")
    (setv form (read-prog (.read-text source :encoding "utf-8"))
          first-patch {"diff" "-(setv value 0)\n+(setv value 1)\n"}
          second-patch {"diff" "-(setv value 0)\n+(setv value 2)\n"})
    (for [[case outcomes expected] [["first pass" [first-patch] first-patch]
                                    ["second pass" [None second-patch] second-patch]
                                    ["exhaustion" [None None] None]]]
      (with [(.subTest self :case case)]
        (setv calls [])
        (defn attempt []
          (setv index (len calls))
          (.assertLess self index (len outcomes) "Unexpected extra edit attempt")
          (.append calls index)
          (get outcomes index))
        (setv policy (compile-prog form {"attempt!" attempt
                                        "none?" (fn [value] (is value None))}))
        (.assertIs self (policy) expected)
        (.assertEqual self calls (list (range (len outcomes))))))))
