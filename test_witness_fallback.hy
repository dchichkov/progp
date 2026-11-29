(import hy unittest project_agent)
(import pathlib [Path])
(import tempfile [TemporaryDirectory])
(import unittest.mock [patch])
(import project_witness [Witness])

(setv goal "Expose the widget gap"
      old "test_prior.hy"
      fresh "test_fresh.hy"
      other "test_other.hy")

(defn source [body]
  (+ "(import unittest)\n"
     "(defclass Candidate [unittest.TestCase]\n"
     "  (defn test_gap [self] " body "))\n"))

(setv red (source "(.assertEqual self 0 1)")
      green (source "(.assertEqual self 1 1)")
      broken (source "(raise (RuntimeError \"fixture error\"))"))

(defclass WitnessFallbackTest [unittest.TestCase]
  (defn setUp [self]
    (setv directory (TemporaryDirectory))
    (.addCleanup self directory.cleanup)
    (setv self.checkout (Path directory.name)
          self.report {"attempts" [] "requests" []}
          self.events []
          self.prompts []))

  (defn files [self]
    (dfor path (.iterdir self.checkout) path.name (.read-bytes path)))

  (defn prove [self prior-source replies [requested-goal goal]]
    (setv prior (Witness goal (* 40 "a") old prior-source)
          pending (iter replies)
          policy (.read-text (.with-name (Path project_agent.__file__) "witness.arti") :encoding "utf-8")
          run {:checkout self.checkout :report self.report
               :witness prior :witness-source policy})
    (defn propose [run stage contract context]
      (.append self.events ["ask"])
      (.append self.prompts [context (self.files)])
      (setv [name text] (next pending))
      (hy.models.Expression [(hy.models.Symbol "acceptance")
                             (hy.models.String name) (hy.models.String text)]))
    (defn check [run stage modules]
      (.assertEqual self (len modules) 1)
      (setv module (str (get modules 0))
            name (+ (.removesuffix module ".hy") ".hy")
            path (/ self.checkout name)
            contents (.read-text path :encoding "utf-8"))
      (.append self.events ["check" name])
      (.assertIn self contents [red green broken])
      {"passed" (= contents green) "failed" (= contents red)
       "tests" 1 "log" (+ "current-" name ".log")})
    (with [ask (patch.object project_agent "ask" :side_effect propose)
           run-check (patch.object project_agent (hy.mangle "run-check") :side_effect check)]
      (project_agent.prove-gap! run {"goal" requested-goal})))

  (defn test_green_prior_is_removed_before_one_fresh_request [self]
    (self.prove green [[fresh red]])
    (.assertEqual self self.events [["check" old] ["ask"] ["check" fresh]])
    (setv [prompt files] (get self.prompts 0))
    (.assertEqual self files {})
    (.assertEqual self (get prompt "test_error") (+ "current-" old ".log"))
    (.assertEqual self (get prompt "previous_test") green)
    (.assertEqual self (self.files) {fresh (.encode red "utf-8")}))

  (defn test_existing_prior_name_is_not_checked_or_overwritten [self]
    (setv original b"; original checkout bytes\r\n")
    (.write-bytes (/ self.checkout old) original)
    (self.prove red [[fresh red]])
    (.assertEqual self self.events [["ask"] ["check" fresh]])
    (.assertEqual self (get self.prompts 0 1) {old original})
    (.assertEqual self (self.files) {old original fresh (.encode red "utf-8")}))

  (defn test_rejected_fresh_candidates_leave_checkout_clean [self]
    (with [(.assertRaises self #(RuntimeError ValueError))]
      (self.prove green [[fresh green] [other broken]]))
    (.assertEqual self self.events [["check" old] ["ask"] ["check" fresh]
                                    ["ask"] ["check" other]])
    (.assertEqual self (get self.prompts 1 1) {})
    (.assertEqual self (self.files) {}))

  (defn test_matching_red_prior_uses_current_check_without_asking [self]
    (setv (get self.report "red") {"failed" True "tests" 37 "log" "old-report.log"})
    (self.prove red [])
    (.assertEqual self self.events [["check" old]])
    (.assertEqual self (self.files) {old (.encode red "utf-8")})
    (.assertIs self (get self.report "red" "failed") True)
    (.assertEqual self (get self.report "red" "tests") 1)
    (.assertEqual self (get self.report "red" "log") (+ "current-" old ".log")))

  (defn test_prior_requires_exact_goal [self]
    (self.prove red [[fresh red]] (+ goal " "))
    (.assertEqual self self.events [["ask"] ["check" fresh]])
    (.assertEqual self (self.files) {fresh (.encode red "utf-8")})))

(when (= __name__ "__main__")
  (unittest.main))
