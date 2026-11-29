(import argparse json os shutil subprocess unittest)
(import pathlib [Path])
(import tempfile [TemporaryDirectory])
(import unittest.mock [patch])
(import agent_forms [compile-agent read-agent])
(import git_publish [git])
(import inference [configure standard])
(import programs [clamp-goal repository])
(import project_agent [attempt! experiment prove-gap! verified-patch!])
(import project_ci [runner])
(import project_forms [edits read-response])
(import repo_files [read-file])
(import runtime [backend-options live-client])

(defclass Backend [unittest.TestCase]
  (defn test-project-default-and-explicit-api [self]
    (setv cli (argparse.ArgumentParser))
    (backend-options cli :allow_subscription True)
    (with [plan (patch "subscription.subscription_client")
           api (patch "runtime.sol_client")
           _ (patch.dict os.environ {"OPENAI_API_KEY" "test-key"})]
      (for [flags [[] ["--subscription"]]]
        (setv [backend _] (live-client (.parse-args cli flags) :prompt_limit None))
        (.assertEqual self backend "subscription")
        (.assert_called_with plan :prompt_limit None))
      (setv plan.side_effect (RuntimeError "Sign in"))
      (with [(.assertRaisesRegex self RuntimeError "Sign in")]
        (live-client (.parse-args cli [])))
      (.assert_not_called api)
      (setv [backend _] (live-client (.parse-args cli ["--api-key"]) :prompt_limit None :output_limit 4096))
      (.assertEqual self backend "api")
      (.assert_called_once_with api "test-key" :prompt_limit None :output_limit 4096)
      (with [folder (TemporaryDirectory)]
        (setv key (/ (Path folder) "example-key"))
        (.write-text key "test-file-key")
        (live-client (.parse-args cli ["--key-file" (str key)]))
        (.assert_called_with api "test-file-key" :prompt_limit 4096 :output_limit 1024)))))

(defclass Project [unittest.TestCase]
  (defn setUp [self]
    (setv folder (TemporaryDirectory) self.folder (.resolve (Path folder.name))
          self.root (/ self.folder "project"))
    (.addCleanup self folder.cleanup)
    (setv env (patch.dict os.environ {"XDG_STATE_HOME" (str (/ self.folder "state"))}))
    (.start env)
    (.addCleanup self env.stop)
    (.mkdir self.root)
    (git self.root "init" "-b" "main")
    (git self.root "config" "user.name" "Test")
    (git self.root "config" "user.email" "test@example.invalid")
    (for [[name source] (.items {"README.md" "A pinned goal.\r\n" "GUIDELINES.md" "Give one sentence and a score."
                                 "code.hy" "(setv value 1)\n" "test_base.hy" "(import unittest)\n"})]
      (.write-bytes (/ self.root name) (.encode source)))
    (.symlink-to (/ self.root "link.md") "README.md")
    (git self.root "add" ".")
    (git self.root "commit" "-m" "Baseline"))

  (defn test-coder-reads-pinned-document [self]
    (setv repo (repository None clamp-goal self.root) prompts [])
    (defn propose [policy prompt]
      (.append prompts [policy prompt])
      {"fixture" True "source" "(min upper (max lower value))"})
    (configure repo propose standard)
    (.write-text (/ self.root "README.md") "Later commit")
    (git self.root "commit" "-am" "Change document")
    (.write-text (/ self.root "local.md") "Untracked")
    (for [name ["link.md" "local.md" "../README.md"]]
      (with [(.assertRaises self ValueError)] (read-file repo name)))
    (setv run (compile-agent (read-agent "(defagent coder [repo goal] (until (satisfies? repo goal) (revise! repo goal (read-file repo \"README.md\"))) repo)")))
    (run repo clamp-goal)
    (.assertIn self "A pinned goal.\r\n" (get prompts 0 1))
    (.assertTrue self (get prompts 0 0 "document_context")))

  (defn test-edit-boundaries [self]
    (setv selected {"code.hy" "(setv value 1)\n"} test "test_new.hy")
    (for [source ["(edits (create \"../escape.hy\" \"x\"))"
                  "(edits (create \".git/x.hy\" \"x\"))"
                  "(edits (replace \"code.hy\" \"missing\" \"2\"))"
                  "(edits (create \"test_new.hy\" \"x\"))"
                  "(edits (replace \"link.md\" \"x\" \"y\"))"
                  "(edits (create \"ok.hy\" \"x\") (unknown))"
                  "(edits) (edits)" "(edits #_ (discard))" "(edits f\"{x}\")"]]
      (with [_ (.subTest self :source source) _ (.assertRaises self ValueError)]
        (edits (read-response source) self.root selected test)))
    (.assertFalse self (.exists (/ self.root "ok.hy")))
    (.assertEqual self {"code.hy" "(setv value 2)\n" "extra.hy" "new"}
                  (edits '(edits (replace "code.hy" "1" "2") (create "extra.hy" "new"))
                         self.root selected test)))

  (defn test-only-clean-assertion-failures-establish-a-gap [self]
    (defn run-test [source]
      (.write-text (/ self.root "test_receipt.hy") source)
      (setv child (subprocess.run [(shutil.which "hy") "-c" runner "test_receipt"]
                    :cwd self.root :capture-output True :text True))
      (.assertEqual self 1 child.returncode child.stderr)
      (json.loads (.removeprefix (get (.splitlines child.stdout) -1) "ARTICODER-RESULT ")))
    (for [second ["(raise (ValueError \"bad test setup\"))" "(.skipTest self \"unsupported\")"]]
      (setv result (run-test (+ "(import unittest) (defclass C [unittest.TestCase] "
                              "(defn test-gap [self] (.fail self)) (defn test-other [self] " second "))")))
      (.assertEqual self result {"tests" 2 "passed" False "failed" False}))
    (.assertEqual self (run-test "undefined-placeholder") {"tests" 0 "passed" False "failed" False})
    (.assertEqual self (run-test "(import unittest) (defclass C [unittest.TestCase] (defn test-goal [self] (.fail self)))")
                  {"tests" 1 "passed" False "failed" True}))

  (defn test-malformed-test-is-repairable [self]
    (setv prompts [] replies (iter ["(acceptance \"test_gap.hy\" \"(\")"
                                    "(acceptance \"test_gap.hy\" \"corrected test\")"]))
    (defn propose [policy prompt]
      (.append prompts prompt)
      {"fixture" True "source" (next replies)})
    (setv run {:checkout self.root :report {"requests" []} :invoke propose}
          invalid {"code" 1 "tests" 0 "passed" False "failed" False "log" "hy.PrematureEndOfInput: missing )"}
          failing {"code" 1 "tests" 1 "passed" False "failed" True "log" "expected 2, got 1"})
    (with [(patch "project_agent.check_project" :side_effect [invalid failing])]
      (setv [name context] (prove-gap! run {})))
    (.assertIn self "missing )" (get prompts 1))
    (.assertEqual self "corrected test" (.read-text (/ self.root name)))
    (.assertEqual self "expected 2, got 1" (get context "failure")))

  (defn test-repair-prompt-fits-with-source-and-diagnostics-intact [self]
    (setv prompts []
          context {"goal" "Implement posting" "milestone" {"claim" "Publish a post"}
                   "documents" {"README.md" (* "r" 90000) "GUIDELINES.md" "Project rules"}
                   "sources" {"board.hy" (* "b" 3300) "GUIDELINES.md" "Project rules"}}
          diagnostic (+ (* "t" 9000) " invalid with binding")
          responses (iter ["(acceptance \"test_post.hy\" \"bad source\")"
                           "(acceptance \"test_post.hy\" \"repaired source\")"]))
    (defn propose [policy prompt]
      (.assertLessEqual self (len (.encode prompt)) 98304)
      (.append prompts (json.loads (get (.split prompt "\n" 2) 2)))
      {"fixture" True "source" (next responses)})
    (setv run {:checkout self.root :report {"requests" []} :invoke propose :context-tokens 32768})
    (with [(patch "project_agent.check_project"
                  :side_effect [{"failed" False "log" diagnostic} {"failed" True "log" "Missing post"}])]
      (prove-gap! run context))
    (setv [first retry] prompts)
    (.assertIn self "README.md" (get first "documents"))
    (.assertEqual self (get retry "documents" "GUIDELINES.md") "Project rules")
    (.assertIn self "sha256" (get retry "documents" "README.md"))
    (.assertIn self "sha256" (get retry "sources" "board.hy"))
    (.assertTrue self (.endswith (get retry "test_error") "invalid with binding"))
    (.assertLess self (len (get retry "test_error")) (len diagnostic))
    (.assertEqual self (get retry "previous_test") "bad source")
    (.assertEqual self (get retry "milestone") (get context "milestone")))

  (defn test-oversize-required-source-is-reported-before-inference [self]
    (setv run {:checkout self.root :report {"requests" []}
               :invoke (fn [#* args] (.fail self "Unexpected model call"))})
    (with [(.assertRaisesRegex self ValueError "test request was not sent")]
      (prove-gap! run {"milestone" {"claim" "Publish a post"} "sources" {"board.hy" (* "é" 210000)}}))
    (.assertNotIn self "rejected_tests" (get run :report)))

  (defn test-missing-edit-anchor-shows-original-source-and-never-runs-ci [self]
    (setv prompts [] report {"attempts" [] "requests" []}
          source (.read-text (/ self.root "code.hy"))
          context {"sources" {"code.hy" source}})
    (defn propose [policy prompt]
      (.append prompts (json.loads (get (.split prompt "\n" 2) 2)))
      {"fixture" True "source" "(edits (replace \"code.hy\" \"(defn main\" \"(defn entry\"))"})
    (with [ci (patch "project_agent.check_project")
           _ (.assertRaisesRegex self ValueError "rejected before CI")]
      (verified-patch! {:checkout self.root :report report :invoke propose} context "test_feature.hy" []))
    (.assertEqual self (len prompts) 2)
    (.assertEqual self (get prompts 1 "retry_source" "text") source)
    (.assertIn self "0 exact matches" (get prompts 1 "retry_source" "reason"))
    (.assertEqual self (.read-text (/ self.root "code.hy")) source)
    (.assert_not_called ci))

  (defn test-retry-when-acceptance-runs-fewer-cases [self]
    (setv run {:checkout self.root :report {"red" {"tests" 2} "baseline" {"tests" 1}
                                             "attempts" [] "requests" []}
               :invoke (fn [policy prompt] {"fixture" True "source" "(edits (replace \"code.hy\" \"1\" \"2\"))"})}
          context {"sources" {"code.hy" "(setv value 1)\n"}})
    (with [check (patch "project_agent.check_project"
                        :return_value {"passed" True "failed" False "tests" 1 "log" "OK"})]
      (.assertIsNone self (attempt! run context "test_goal.hy" ["test_base"]))
      (.assertEqual self check.call_count 1))
    (.assertEqual self (.read-text (/ self.root "code.hy")) "(setv value 1)\n"))

  (defn test-bootstrap-publication-and-continuation [self]
    (setv out (/ self.folder "run") calls [])
    (defn propose [policy prompt]
      (.append calls prompt)
      {"subscription" True "usage" {"input_tokens" 100 "output_tokens" 10}
       "source" (get ["(inspect [\"code.hy\"])"
        "(milestone \"Return two\" [\"code.hy\"] \"Then return three\")"
        "(acceptance \"test_goal.hy\" \"frozen test\")"
        "(edits (replace \"code.hy\" \"1\" \"0\"))"
        "(edits (replace \"code.hy\" \"1\" \"2\") (create \"extra.hy\" \"value\"))"
        "(review \"The constant directly expresses the goal.\" 8)"] (- (len calls) 1))})
    ;; Supply controlled CI observations to exercise the orchestration independently of macOS.
    (defn check [root modules]
      (setv regression (= modules ["test_base"])
            passes (or regression (= (.read-text (/ root "code.hy")) "(setv value 2)\n")))
      {"tests" 1 "passed" passes "failed" (not passes) "log" (if passes "OK" "value differs")})
    (with [(patch "project_agent.check_project" :side_effect check)]
      (setv report (experiment self.root "HEAD" None "Return two" propose out :branch "review/result" :backend "subscription")))
    (.assertEqual self "passed" (get report "status") report)
    (.assertEqual self "subscription" (get report "backend"))
    (.assertIsNone self (get report "estimated_usd"))
    (for [receipt (get report "requests")]
      (.assertIsNone self (get receipt "estimated_usd"))
      (.assertEqual self 100 (get receipt "usage" "input_tokens")))
    (.assertEqual self 2 (len (get report "attempts")))
    (.assertIn self "(setv value 1)" (get calls 1))
    (.assertEqual self "main" (git self.root "branch" "--show-current"))
    (.assertEqual self "" (git self.root "status" "--porcelain"))
    (.assertEqual self "value" (git self.root "show" "review/result:extra.hy"))
    (setv previous (/ out "report.json"))
    (git self.root "branch" "-f" "review/result" "HEAD")
    (defn stop [policy prompt]
      (.assertIn self "Then return three" prompt)
      {"error" "end of test"})
    (with [(patch "project_agent.check_project" :return_value {"tests" 1 "passed" True "failed" False "log" "OK"})]
      (setv early (experiment self.root "HEAD" None "" stop (/ self.folder "early") previous)
            following (experiment self.root None None "" stop (/ self.folder "following") previous)))
    (.assertEqual self [] (get early "requests"))
    (.assertEqual self (get report "commit") (get following "base"))
    (.assertEqual self "end of test" (get following "error"))
    (.assertFalse self (.exists (/ self.folder "following" "change.patch")))
    (.clear calls)
    (with [(patch "project_agent.check_project" :side_effect check)]
      (setv conflict (experiment self.root "HEAD" None "Return two" propose (/ self.folder "conflict") :branch "main")))
    (.assertEqual self (get conflict "status") "failed")
    (.assertIn self "already exists" (get conflict "error"))
    (.assertEqual self (get report "base") (git self.root "rev-parse" "main"))))

(when (= __name__ "__main__") (unittest.main))
