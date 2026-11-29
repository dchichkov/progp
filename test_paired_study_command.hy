(import io json sys unittest)
(import contextlib [redirect-stdout redirect-stderr])
(import pathlib [Path])
(import tempfile [TemporaryDirectory])
(import unittest.mock [patch])
(import project_trials :as trials)
(import run_budget :as budget)
(import project_fixture [check-fixture])
(import test_family_transfer [checked-store])

(defn deployed-store [case root]
  (with [_ (patch "project_ci.check_project" :side-effect check-fixture)
         _ (patch "project_agent.check_project" :side-effect check-fixture)
         _ (patch "harness_evolution.check_project" :side-effect check-fixture :create True)
         _ (patch "project_trials.check_project" :side-effect check-fixture)]
    (checked-store case root)))

(defn command [case args [help-only False]]
  (setv output (io.StringIO))
  (with [_ (patch.object sys "argv" (+ ["project_trials.hy"] args))
         _ (redirect-stdout output) _ (redirect-stderr output)]
    (try (trials.main)
      (except [e SystemExit]
        (.assertTrue case (and help-only (= e.code 0)) (.getvalue output)))))
  (.getvalue output))

(defn require-limits [case]
  (setv help (command case ["--help"] True))
  (for [flag ["--row-tokens" "--row-seconds"]]
    (.assertIn case flag help "The ordinary study command must expose both row limits.")))

(defn exercise [case store out mode starts [limits None]]
  ;; One stock task, both developers, and the CLI's normal counterbalanced repeats.
  (setv task (get (trials.tasks) 0) make-replay trials.fixture-model
        parent (budget.active.get))
  (defn replay [task]
    (setv scope (budget.active.get))
    (.append starts scope)
    (when limits
      (.assertIsNotNone case scope)
      (.assertIsNot case scope parent)
      (.assertLessEqual case (.time-left scope) (get limits 1))
      (.assertLessEqual case (.time-left scope) (+ (.time-left parent) 0.1))
      (with [_ (.assertRaises case ValueError)] (.reserve scope (+ 1 (get limits 0)))))
    (make-replay task))
  (defn local-client [#** kwargs]
    (setv delegate (replay task))
    (fn [policy prompt]
      (| (delegate policy prompt) {"usage" {"input_tokens" 12 "output_tokens" 4 "total_tokens" 16}})))
  (with [_ (patch.object trials "tasks" :return-value [task])
         _ (patch.object trials "fixture_model" :new replay)
         _ (patch "subscription.subscription_client" :new local-client)
         _ (patch "project_agent.check_project" :side-effect check-fixture)
         _ (patch "project_trials.check_project" :side-effect check-fixture)]
    (command case (+ [mode "--store" (str store) "--out" (str out) "--repeats" "2"]
                     (if limits ["--row-tokens" (str (get limits 0)) "--row-seconds" (str (get limits 1))] []))))
  (.assertIs case (budget.active.get) parent)
  (setv path (/ out "report.json"))
  (.assertTrue case (.is-file path))
  (setv report (json.loads (.read-text path)) rows (get report "trials"))
  (.assertEqual case (get report "mode") (cut mode 2 None))
  (.assertCountEqual case (lfor row rows #((get row "role") (get row "repeat")))
                     (lfor role trials.roles n [1 2] #(role n)))
  rows)

(defn check-publications [case store out rows]
  (setv [pins _] (trials.read-strategies store))
  (.assertNotEqual case (. (get pins "winner") id) (. (get pins "incumbent") id))
  (for [row rows]
    (.assertEqual case (.get row "status") "passed" (repr row))
    (.assertIs case (get row "holdout" "passed") True)
    (.assertEqual case (get row "holdout" "tests") 2)
    (setv pin (get pins (get row "role")) path (Path (get row "run_report")))
    (.assertTrue case (.is-file path))
    (setv publication (json.loads (.read-text path)) strategy (.get publication "strategy" {}))
    (.assertEqual case (.get strategy "revision") pin.id)
    (.assertEqual case (.get strategy "sha256") (trials.digest pin.source))
    (.assertEqual case (.get publication "status") "passed")
    (setv tip (trials.git (/ out (get row "task")) "rev-parse" (+ "refs/heads/" (get row "branch"))))
    (.assertNotEqual case tip (get row "base"))
    (.assertEqual case tip (.get publication "commit"))
    (.assertEqual case tip (.get row "commit"))))

(defclass FixturePreflight [unittest.TestCase]
  (defn test-ordinary-unlimited-command [self]
    (with [tmp (TemporaryDirectory)]
      (setv root (Path tmp) store (deployed-store self root))
      (for [mode ["--fixture" "--live"]]
        (setv out (/ root mode) starts [] rows (exercise self store out mode starts))
        (.assertEqual self (len starts) (len rows))
        (check-publications self store out rows)))))

(defclass PairedStudyCommand [unittest.TestCase]
  (defn test-admission-and-denial-at-the-command-boundary [self]
    (require-limits self)
    (with [tmp (TemporaryDirectory)]
      (setv root (Path tmp) store (deployed-store self root) tokens 1000000)
      (for [mode ["--fixture" "--live"]]
        (setv out (/ root mode) starts [] seconds (if (= mode "--fixture") 300 1800))
        (with [_ (budget.run-budget (* 8 tokens) 900)]
          (setv rows (exercise self store out mode starts #(tokens seconds))))
        (check-publications self store out rows)
        (.assertEqual self (len (set (map id starts))) (len rows))
        (for [row rows]
          (setv calls (get row "serial_requests"))
          (.assertGreater self calls 0)
          (when (= mode "--live")
            (setv measured (lfor r (.get row "provider_receipts" []) (get r "usage" "total_tokens")))
            (.assertEqual self measured (* [16] calls))
            (.assertLessEqual self (sum measured) tokens)))
        (setv denied (/ root (+ mode "-denied")) starts [])
        (with [parent (budget.run-budget 1 900)]
          (.reserve parent 1)
          (try
            (setv rows (exercise self store denied mode starts #(tokens seconds)))
            (finally (.settle parent 1 {"input_tokens" 0 "output_tokens" 0}))))
        (.assertEqual self starts [])
        (for [row rows]
          (.assertEqual self (.get row "status") "repair-failed")
          (.assertRegex self (.get row "error" "") "(?i)token|budget")
          (.assertEqual self (get row "serial_requests") 0)
          (.assertFalse self (.get row "commit"))
          (.assertEqual self (trials.git (/ denied (get row "task")) "for-each-ref" "--format=%(refname)" (+ "refs/heads/" (get row "branch"))) ""))))))
