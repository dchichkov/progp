(import json unittest)
(import pathlib [Path])
(import tempfile [TemporaryDirectory])
(import unittest.mock [patch])
(import agent_forms [compile-agent read-agent source-of])
(import chat_capabilities [capabilities])
(import chat_coding [job-directory])
(import chat_inspection [inspect-expression])
(import git_publish [git])
(import inference [CallBudget])
(import plan_submission [plan-scope reserve])
(import programs [clamp-goal repository satisfies?])
(import project_agent [ask])
(import repo_files [snapshot])
(import work [budget-summary cost-summary observe queries])

(defn project [folder]
  (setv root (Path folder))
  (git root "init" "--quiet")
  (.write-text (/ root "TODO.md") "# Work\n\n- [x] ship\n- [ ] verify\n  on a fork\n")
  (.write-text (/ root "GUIDELINES.md") "Keep it small.\nMeasure it.\n")
  (git root "add" "TODO.md" "GUIDELINES.md")
  (git root "-c" "user.name=Test" "-c" "user.email=test@example.test"
       "-c" "commit.gpgsign=false" "commit" "--quiet" "-m" "Work")
  root)

(defclass Work [unittest.TestCase]
  (defn test-checked-coder-uses-bound-work-as-evidence [self]
    (with [folder (TemporaryDirectory)]
      (setv root (project folder) prompts []
            repo (repository (fn [p] (.append prompts p) "(min upper (max lower value))") clamp-goal root)
            trial (| clamp-goal {:contract "Repair the upper bound." :hidden "PRIVATE-JUDGE"})
            (get repo :budget) (CallBudget 4)
            actor '(defagent repair [repo trial]
                     (let [backlog (todo 2 1)]
                       (let [target (goal)]
                         (revise! repo target
                           (context backlog (context (guidelines 2 1)
                             (context (goal) (context (plan) (context (step) (context (budget) (cost)))))))))) repo))
      (.write-text (/ root "TODO.md") "- uncommitted")
      ((compile-agent (read-agent (source-of actor))) repo trial)
      (.assertTrue self (satisfies? repo clamp-goal))
      (setv p (get prompts 0))
      (for [value ['(todo (item open "verify\n  on a fork")) '(guidelines "Measure it.\n")
                   `(goal ~(get trial :contract)) `(plan ~actor)
                   `(step ~(get actor 3 2 2)) '(calls-left 4) '(repairs-left 3) '(estimated-usd None)]]
        (.assertIn self (source-of value) p))
      (.assertNotIn self "uncommitted" p)
      (.assertNotIn self "PRIVATE-JUDGE" p)
      (.assertTrue self (get repo :read-document))
      (.assertEqual self (get (budget-summary repo) "repairs-left") 2)))

  (defn test-project-model-asks-for-work [self]
    (with [folder (TemporaryDirectory)]
      (setv root (project folder) prompts []
            batch (source-of `(inspect ~@queries))
            report {"goal" "Review the backlog." "requests" [] "backend" "subscription"})
      (defn invoke [_ prompt]
        (.append prompts prompt)
        {"source" (if (= (len prompts) 1) batch "(review \"Done\" 8)")
         "subscription" True "usage" {"input_tokens" 21 "output_tokens" 7}})
      (with [_ (plan-scope)]
        (setv result (ask {:report report :snapshot (snapshot root) :invoke invoke}
                       "review" "Assess the work." {})))
      (.assertEqual self result '(review "Done" 8))
      (setv seen (hy.read (get (json.loads (get (.split (get prompts 1) "\n" 2) 2)) "work")))
      (for [q queries] (.assertIn self (source-of q) (get prompts 0)))
      (.assertIn self '(todo (item done "ship") (item open "verify\n  on a fork")) seen)
      (.assertIn self '(plan None) seen)
      (.assertIn self '(step "review") seen)
      (.assertIn self '(goal "Review the backlog.") seen)
      (.assertIn self '(plan-calls-left 31) (get seen 6))
      (.assertEqual self (get seen 7)
        '(cost (calls 1) (input-tokens 21) (output-tokens 7) (cached-input-tokens None)
               (uncached-input-tokens None) (total-tokens 28) (estimated-usd None)))))

  (defn test-work-is-independent-of-source-excerpts [self]
    (setv prompts [] replies (iter ["(todo)" "(context-read \"goal\" \"\" 1 1)" "(review \"ok\" 8)"]))
    (defn invoke [_ p] (.append prompts p) {"source" (next replies) "fixture" True})
    (ask {:report {"requests" []} :invoke invoke} "review" "Review."
         {"goal" "inspect the current goal"})
    (.assertIn self "(work (todo))" (get prompts 1))
    (.assertIn self "requested_excerpt" (get prompts 2)))

  (defn test-cost-keeps-zero-and-missing-usage-distinct [self]
    (setv zero {"usage" {"input_tokens" 0 "output_tokens" 0 "input_tokens_details" {"cached_tokens" 0}}
                "estimated_usd" 0.0}
          partial {"usage" {"output_tokens" 2} "estimated_usd" 0.125}
          subscription {"usage" {"input_tokens" 5 "output_tokens" 0 "cached_input_tokens" 5}})
    (.assertEqual self (cost-summary {:calls [zero]})
                  {"calls" 1 "input-tokens" 0 "output-tokens" 0 "cached-input-tokens" 0
                   "uncached-input-tokens" 0 "total-tokens" 0 "estimated-usd" 0.0})
    (.assertEqual self (cost-summary {:calls [zero partial]})
                  {"calls" 2 "input-tokens" None "output-tokens" 2 "cached-input-tokens" None
                   "uncached-input-tokens" None "total-tokens" None "estimated-usd" 0.125})
    (.assertEqual self (cost-summary {:calls [subscription] :backend "subscription"})
                  {"calls" 1 "input-tokens" 5 "output-tokens" 0 "cached-input-tokens" 5
                   "uncached-input-tokens" 0 "total-tokens" 5 "estimated-usd" None}))

  (defn test-cost-counts-nested-children-once [self]
    (defn receipt [input cached output usd]
      {"usage" {"input_tokens" input "output_tokens" output "input_tokens_details" {"cached_tokens" cached}}
       "usd" usd})
    (setv leaf {"cost" (cost-summary {:calls [(receipt 4 4 1 0.125)]})}
          child-report {"requests" [(receipt 8 0 2 0.25)] "children" [leaf]}
          child {"cost" (cost-summary {:report child-report}) "children" [leaf]}
          sibling {"cost" (cost-summary {:calls [(receipt 6 2 0 0.125)]})}
          report {"requests" [(receipt 10 3 3 0.5)] "children" [child sibling]})
    (.assertEqual self (cost-summary {:report report})
                  {"calls" 4 "input-tokens" 28 "output-tokens" 6 "cached-input-tokens" 9
                   "uncached-input-tokens" 19 "total-tokens" 34 "estimated-usd" 1.0}))

  (defn test-cost-and-limit-scope [self]
    (setv receipt {"usage" {"input_tokens" 8 "output_tokens" 2} "estimated_usd" 0.25}
          child {"calls" 1 "input-tokens" 8 "output-tokens" 2 "estimated-usd" 0.25}
          report {"requests" [receipt] "children" [{"cost" child}]})
    (.assertEqual self (cost-summary {:report report})
                  {"calls" 2 "input-tokens" 16 "output-tokens" 4 "cached-input-tokens" None
                   "uncached-input-tokens" None "total-tokens" 20 "estimated-usd" 0.5})
    (.assertEqual self (get (cost-summary {:calls [] :backend "subscription"}) "estimated-usd") None)
    (.assertEqual self (get (cost-summary {:calls []}) "estimated-usd") 0)
    (.assertEqual self (get (cost-summary {:calls [{"usd" 0.0}]}) "input-tokens") None)
    (.assertEqual self (get (cost-summary {:report {"requests" [] "children" [{"estimated_usd" 1.0}]}}) "calls") None)
    (with [_ (plan-scope)]
      (reserve "forks")
      (with [_ (plan-scope)] (.assertEqual self (get (budget-summary {}) "plan-forks-left") 7)))
    (.assertEqual self (budget-summary {}) {}))

  (defn test-desktop-uses-this-chats-pinned-run [self]
    (with [folder (TemporaryDirectory)]
      (setv root (project folder) base (git root "rev-parse" "HEAD"))
      (with [_ (patch "chat_inspection.project_root" root) _ (patch "chat_coding.ROOT" root)]
        (defn inspect [thread q]
          (hy.read (inspect-expression (source-of `(eval ~q)) None thread None None {} "fixture" False)))
        (for [q queries] (.assertIn self (source-of `(eval ~q)) (source-of (capabilities False))))
        (.assertEqual self (inspect "idle" '(goal)) '(goal None))
        (setv job (job-directory "active" "one") run (/ job "run"))
        (.mkdir run :parents True)
        (.write-text (/ job "request.json") (json.dumps {"base" base "goal" "Fix the board."}))
        (.write-text (/ run "report.json") (json.dumps {"status" "running" "step" "edit" "requests" []
          "milestone" {"claim" "Accept posts." "files" ["board.hy"] "next_goal" "Review posts."}
          "budget" {"context-tokens" 32000}}))
        (.write-text (/ root "TODO.md") "- newer")
        (git root "-c" "user.name=Test" "-c" "user.email=test@example.test"
             "-c" "commit.gpgsign=false" "commit" "-qam" "New backlog")
        (.assertEqual self (inspect "active" '(todo 1 1)) '(todo (item done "ship")))
        (.assertEqual self (inspect "idle" '(todo)) '(todo (item open "newer")))
        (.assertEqual self (inspect "active" '(plan)) '(plan (milestone "Accept posts." ["board.hy"] "Review posts.")))
        (.assertEqual self (inspect "active" '(step)) '(step "edit"))
        (with [(.assertRaises self ValueError)] (inspect "active" '(todo 0 3)))
        (.assertEqual self (inspect "active" '(goal)) '(goal "Fix the board."))
        (.assertEqual self (inspect "active" '(budget)) '(budget (context-tokens 32000)))
        (.assertEqual self (inspect "idle" '(plan)) '(plan None))
        (.assertEqual self (observe '(guidelines) {}) '(guidelines None))))))
