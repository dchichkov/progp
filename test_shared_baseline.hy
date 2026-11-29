(import unittest)
(import concurrent.futures [ThreadPoolExecutor])
(import contextvars [copy-context])
(import pathlib [Path])
(import tempfile [TemporaryDirectory])
(import threading [Event])
(import unittest.mock [patch])
(import git-publish [git])
(import project-agent :as agent)
(import project-ci :as ci)

(defclass SharedBaseline [unittest.TestCase]
  (defn test_joins_pass_and_retries_failures [self]
    (setv entered (Event) joined (Event) release (Event) calls [] kinds []
          result {"passed" True "log" ["clean"]})
    (defn check []
      (.append calls 1)
      (.set entered)
      (assert (.wait release 5))
      result)
    (defn record [kind]
      (.append kinds kind)
      (when (= kind "joined") (.set joined)))
    (defn obtain []
      (ci.shared-baseline (fn [] "pin") ["tests"] check record))
    (with [_ (ci.share-baselines) pool (ThreadPoolExecutor :max_workers 2)]
      (setv launch (fn [] (.submit pool (. (copy-context) run) obtain))
            first (launch))
      (try
        (.assertTrue self (.wait entered 5))
        (setv second (launch))
        (.assertTrue self (.wait joined 5))
        (finally (.set release)))
      (.append (get (.result first) "log") "local change")
      (.assertEqual self (get (.result second) "log") ["clean"])
      (.assertEqual self (get (obtain) "log") ["clean"])
      (.assertEqual self kinds ["executed" "joined" "reused"])
      (.assertEqual self calls [1])
      (for [first-result [{"passed" False} (ValueError "failed")]]
        (setv values (iter [first-result {"passed" True}]))
        (defn retry []
          (setv v (next values))
          (when (isinstance v Exception) (raise v))
          v)
        (defn attempt [] (ci.shared-baseline (fn [] (id values)) ["m"] retry kinds.append))
        (if (isinstance first-result Exception)
            (with [(.assertRaises self ValueError)] (attempt))
            (.assertFalse self (get (attempt) "passed")))
        (.assertTrue self (get (attempt) "passed"))
        (.assertEqual self (cut kinds -2 None) ["executed" "executed"])))
    (setv other [])
    (ci.shared-baseline (fn [] "pin") ["tests"] (fn [] (.append other "fresh")) kinds.append)
    (.assertEqual self other ["fresh"]))

  (defn test_checkout_eligibility_and_stage_boundary [self]
    (import audit)
    (with [folder (TemporaryDirectory)]
      (setv tmp (Path folder) repo (/ tmp "repo") checkout (/ tmp "trial") mods ["a" "b"])
      (.mkdir repo)
      (git repo "init" "-qb" "main")
      (.write-text (/ repo ".gitignore") "*.local\n")
      (.write-text (/ repo "value") "old")
      (git repo "add" ".")
      (git repo "-c" "user.name=Test" "-c" "user.email=test@progp.test" "-c" "commit.gpgsign=false" "commit" "-qm" "Seed")
      (git tmp "clone" "-q" (str repo) (str checkout))
      (setv sha (git repo "rev-parse" "HEAD") calls []
            run {:checkout checkout :snapshot {:root repo :commit sha}
                 :invoke (audit.Journal None (/ tmp "activity.sqlite3") "fixture")
                 :report {"base" sha "requests" []}}
            go (fn [[stage "baseline-ci"] [modules mods]] (agent.run-check run stage modules)))
      (defn check [root modules]
        (.append calls (list modules))
        {"passed" True "failed" False "code" 0 "tests" 1 "log" "ok"})
      (with [_ (ci.share-baselines) _ (patch.object agent "check_project" check)]
        (go) (go)
        (.assertEqual self (get run :report "baseline_disposition") "reused")
        (go "regression-ci") (go "acceptance-ci")
        (.assertEqual self (len calls) 3)
        (with [_ (ci.ci-workers 1)] (go) (go))
        (go "baseline-ci" ["b" "a"])
        (.assertEqual self (len calls) 5)
        (for [file ["value" "scratch.local" "untracked"]]
          (setv path (/ checkout file))
          (.write-text path "changed")
          (go)
          (.assertEqual self (get run :report "baseline_disposition") "executed")
          (if (= file "value") (git checkout "restore" "--" file) (.unlink path)))
        (.assertEqual self (len calls) 8)
        (go)
        (.assertEqual self (len calls) 8)))))
