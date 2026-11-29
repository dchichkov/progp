(import json unittest)
(import project-agent [ask])
(import coder-context :as ctx)

(defclass ProjectPrefix [unittest.TestCase]
  (defn test_shared_inputs_precede_goal_and_keep_originals [self]
    (setv prompts [] common (* ";; framework detail\n" 270)
          src (+ "(defn first-helper [] 1)\n" common "(defn last-helper [] 2)\n"))
    (defn answer [policy prompt]
      (.append prompts prompt)
      {"source" "(inspect [\"a.hy\"])" "fixture" True})
    (setv run {:invoke answer :report {"requests" []} :confirm-tokens 100000})
    (for [[goal sources] [["first goal" {"b.hy" common "a.hy" src}]
                          ["other goal" {"b.hy" common "a.hy" src}]]]
      (ask run "plan" "Return one inspected file." {"goal" goal "sources" sources}))
    (setv [a b] prompts)
    (.assertEqual self (get (.split a "\"goal\"" 1) 0) (get (.split b "\"goal\"" 1) 0))
    (setv body (json.loads (get (.split a "\n" 2) 2)))
    (.assertEqual self (list (get body "sources")) ["b.hy" "a.hy"])
    (.assertEqual self (get body "sources" "b.hy") common)
    (.assertEqual self (get body "sources" "a.hy" "definitions" -1) [272 "(defn last-helper [] 2)"])
    (setv view (ctx.for-stage "protocol" "contract" "plan" {"sources" {"a.hy" src}}))
    (.assertEqual self (get (ctx.read view "sources" "a.hy" 272 1) "text") "(defn last-helper [] 2)")))
