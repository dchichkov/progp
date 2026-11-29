(import unittest project_agent)
(import pathlib [Path])
(import unittest.mock [patch])
(import prog_eval [compile-prog read-prog])
(import project_agent [verified-patch!])

(defclass EditRetryTest [unittest.TestCase]
  (defn test-host-enforces-budget-and-verified-result [self]
    (for [[body expected calls] [["42" "verified patch" 0]
                                 ["(do (attempt!) (attempt!) (attempt!))" "No further" 2]]]
      (with [_ (patch.object Path "read_text" :return_value f"(defprog retry [] {body})")
             edit (patch.object project_agent (hy.mangle "attempt!") :return_value None)]
        (with [(.assertRaisesRegex self ValueError expected)]
          (verified-patch! {:report {"attempts" []} :checkout (Path.cwd)} {} "test_feature.hy" []))
        (.assertEqual self edit.call_count calls))))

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
