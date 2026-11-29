(import unittest)
(import inspect [signature])
(import pathlib [Path])
(import tempfile [TemporaryDirectory])
(import git_publish [git])
(import plan_project [project-goal project-repository])
(import plan_submission [check-program project-caps read-plan])
(import run_budget [active run-budget used-tokens])

(defclass CheckedTokenFallback [unittest.TestCase]
  (defn test_fallback_only_on_child_reservation_denial [self]
    (setv caps (project-caps) allocate (.get caps "with-tokens"))
    (.assertTrue self (callable allocate) "Missing checked with-tokens capability")
    (try
      (.bind (signature allocate) 80 (fn [] None) (fn [] None))
      (except [TypeError]
        (.fail self "Checked with-tokens must accept a third argument: a lazy denial fallback")))
    (setv remaining (get caps "remaining-tokens")
          form (read-plan "(run-plan (defprog recover [repo worker goal] (with-tokens (worker repo goal) (fn [] (worker repo \"body\")) (fn [] (worker repo (remaining-tokens))))) coder (goal \"Keep the pinned repository when tokens are unavailable\" \"test_checked_token_fallback\"))")
          execute (check-program (get form 1) True)
          declaration (get form 3)
          goal (project-goal (str (get declaration 1)) (str (get declaration 2)))
          requested 80 events [] body-errors [] provider-calls [])
    (defn worker [project signal]
      (.assertIs self project repo)
      (cond
        (is signal goal)
        (do (.append events ["effect" (remaining) (used-tokens)]) requested)
        (= signal "body")
        (do
          (.append events ["body" (remaining) (used-tokens)])
          (try
            (.reserve (.get active) 41)
            (except [error Exception]
              (.append body-errors error)
              (raise)))
          (.fail self "The admitted 40-token child unexpectedly reserved 41 tokens"))
        True
        (do
          (.append events ["fallback" signal (used-tokens)])
          (.assertIs self (.get active) caller)
          project)))
    (defn invoke [policy prompt]
      (.append provider-calls True)
      (.fail self "The checked supervisor must not call a provider"))
    (with [scratch (TemporaryDirectory)]
      (setv root (/ (Path scratch) "repo") output (/ (Path scratch) "output"))
      (.mkdir root)
      (.mkdir output)
      (git root "init" "-q")
      (.write-text (/ root "README.md") "Checked token fallback.\n")
      (git root "add" "README.md")
      (git root "-c" "user.name=Test" "-c" "user.email=test@progp.test" "commit" "-qm" "Seed")
      (setv repo (project-repository root "HEAD" output invoke))
      (with [(run-budget 100 None)]
        (setv caller (.get active))
        (.assertEqual self (remaining) 100)
        (.reserve caller 30)
        (setv held (.snapshot caller))
        (.assertIs self (execute repo worker goal) repo)
        (.assertEqual self events [["effect" 70 0] ["fallback" 70 0]])
        (.assertEqual self (.snapshot caller) held)
        (.assertEqual self [(remaining) (used-tokens)] [70 0])
        (.clear events)
        (setv requested 40)
        (with [raised (.assertRaises self Exception)]
          (execute repo worker goal))
        (.assertEqual self events [["effect" 70 0] ["body" 40 0]])
        (.assertEqual self (len body-errors) 1)
        (.assertIs self raised.exception (get body-errors 0))
        (.assertIs self (.get active) caller)
        (.assertEqual self (.snapshot caller) held)
        (.assertEqual self [(remaining) (used-tokens)] [70 0])
        (.assertEqual self provider-calls [])))))
