(import hy inspect json os unittest prog_library project_trials)
(import contextlib [closing])
(import unittest.mock [patch])
(import agent_forms [source-of])
(import mail_store [member? read-since])
(import project_fixture [check-fixture])
(import test_family_transfer [checked-store run-trials])
(import test_run_usage_review [RunReviewFixture private-prompt private-reply private-mail])

(setv finding-head (hy.models.Symbol "usage-finding"))

(defn finding? [form]
  (and (isinstance form hy.models.Expression) (> (len form) 0)
       (= (get form 0) finding-head)))

(defclass StudyUsageFixture [RunReviewFixture]
  (defn assess [self journal board reviewer topic]
    (setv bind (getattr prog_library (hy.mangle "usage-review-run-bindings") None))
    (.assertTrue self (callable bind) "The existing run-scoped usage binding is required")
    (try
      (setv caps (bind journal board reviewer topic #(journal.path reviewer (source-of topic))))
      (except [err Exception] (.fail self (str err))))
    (self.run-review caps))

  (defn other-journal [self]
    (setv path self.journal-path journal self.journal)
    (try
      (setv self.journal-path (/ self.root "different-run.sqlite3")
            self.journal (self.open-journal))
      (self.record-call "test" "rejected")
      (with [db (closing (.connect self.journal))]
        (.execute db "CREATE TABLE project_checks (id INTEGER PRIMARY KEY, started_at TEXT NOT NULL, stage TEXT NOT NULL, module_count INTEGER, seconds REAL, outcome TEXT)"))
      (for [_ (range 3)] (self.record-check "reproduce" "error"))
      self.journal
      (finally (setv self.journal-path path self.journal journal))))

  (defn received [self board reader topic]
    (get (read-since board reader topic 0) 0))

  (defn findings [self board reader topic]
    (lfor notice (self.received board reader topic)
          :setv body (get (hy.read notice) -1)
          :if (finding? body) body))

  (defn one-finding [self board reader topic]
    (setv findings (self.findings board reader topic))
    (.assertEqual self (len findings) 1)
    (.assertEqual self (len (get findings 0)) 4)
    (get findings 0))

  (defn run-arm [self store name]
    (setv out (/ self.root name) providers [] calls [])
    (with [_ (patch.object project_trials "study" :new (fn [s o n factory] factory))]
      (setv first-run (run-trials store out True)
            second-run (run-trials store out True)))
    (for [task (project_trials.tasks)]
      (.extend providers (lfor role project_trials.roles (first-run)))
      (.extend providers (reversed (lfor role project_trials.roles (second-run)))))
    (setv queue (iter providers))
    (defn factory []
      (setv provider (next queue))
      (fn [#* args #** kwargs]
        (.append calls 1)
        (provider #* args #** kwargs)))
    (project_trials.study store out 2 factory)
    (setv path (/ out "report.json"))
    (.assertTrue self (.is-file path) "The paired study must produce a real report")
    (setv report (json.loads (.read-text path))
          verdicts (sorted (lfor row (get report "trials")
                            [(get row "task") (get row "role") (get row "repeat") (get row "status")])))
    (.assertTrue self
      (any (gfor row (get report "trials")
        (and (= (get row "status") "holdout-failed")
             (= (.get (.get row "holdout" {}) "tests") 2)
             (is (.get (.get row "holdout" {}) "passed") False))))
      "Keep a verified losing trial in the comparison")
    #(path report (len calls) verdicts))

  (defn setUp [self]
    (.setUp (super))
    (setv self.allowed (self.open-board (/ self.root "allowed.sqlite3")))
    (self.seed-board self.allowed)
    (for [board [self.board self.allowed]]
      (self.assess self.journal board self.reviewer self.topic)
      (.assertEqual self (self.findings board self.reviewer self.topic) []
        "One reproduce error must not produce a finding"))
    (setv other (self.other-journal))
    (for [board [self.board self.allowed]]
      (self.assess other board self.reviewer self.topic))
    (setv self.control-other (self.one-finding self.board self.reviewer self.topic)
          self.allowed-other (self.one-finding self.allowed self.reviewer self.topic)
          hidden-topic (hy.read "(topic private-usage-review)")
          hidden-reviewer "private-usage-reviewer")
    (with [self.board]
      (.execute self.board "INSERT INTO members(topic,actor) VALUES (?,?)"
        [(source-of hidden-topic) hidden-reviewer]))
    (.assertFalse self (member? self.board self.reviewer (source-of hidden-topic)))
    (self.record-check "reproduce" "error")
    (self.assess self.journal self.board hidden-reviewer hidden-topic)
    (setv self.hidden (self.one-finding self.board hidden-reviewer hidden-topic))
    (.assertEqual self (self.findings self.board self.reviewer self.topic) [self.control-other])
    (self.assess self.journal self.allowed self.reviewer self.topic)
    (setv visible (self.findings self.allowed self.reviewer self.topic))
    (.assertEqual self (len visible) 2 "Two errors add exactly one current-run finding")
    (setv self.current (get visible 1))
    (.assertEqual self (list (cut self.current 0 3))
      (list (hy.read "(usage-finding reproduce-error 2)")))
    (.assertNotEqual self (get self.current 3) (get self.allowed-other 3))
    (.assertNotEqual self (get self.hidden 3) (get self.control-other 3))
    (self.assess self.journal self.allowed self.reviewer self.topic)
    (.assertEqual self (self.findings self.allowed self.reviewer self.topic) visible)
    (with [_ (patch.dict os.environ {"XDG_STATE_HOME" (str (/ self.root "state"))
                                     "GIT_CONFIG_GLOBAL" (str (/ self.root "empty-git-config"))
                                     "GIT_CONFIG_NOSYSTEM" "1"})
           _ (patch.dict project_trials.policy {})
           _ (patch "project_ci.check_project" :side-effect check-fixture)
           _ (patch "project_agent.check_project" :side-effect check-fixture)
           _ (patch "harness_evolution.check_project" :side-effect check-fixture :create True)
           _ (patch "project_trials.check_project" :side-effect check-fixture)]
      (setv store (checked-store self self.root)
            self.control-study (self.run-arm store "control-study")
            self.allowed-study (self.run-arm store "allowed-study")))
    (.assertGreater self (get self.control-study 2) 0)
    (.assertEqual self (get self.control-study 2) (get self.allowed-study 2)
      "Compare observed calls using the same recorded-provider queues and policy")
    (.assertEqual self (get self.control-study 3) (get self.allowed-study 3)))

  (defn publisher [self]
    (setv publish (getattr project_trials "publish_review" None))
    (.assertTrue self (callable publish))
    publish)

  (defn grant [self path]
    #((str (.resolve path)) self.reviewer (source-of self.topic)))

  (defn publish-context [self board path [options None]]
    (setv before (self.received board self.reviewer self.topic) publish (self.publisher))
    (try
      (publish path board self.reviewer self.topic (self.grant path) #** (or options {}))
      (except [err Exception] (.fail self (+ "Study review failed: " (str err)))))
    (setv after (self.received board self.reviewer self.topic))
    (.assertEqual self (cut after 0 (len before)) before)
    (cut after (len before) None))

  (defn summary [self report]
    (hy.read (source-of (project_trials.study-summary report))))

  (defn delivered-body [self notices]
    (.assertEqual self (len notices) 1 "Expected one newly delivered study-review notice")
    (get (hy.read (get notices 0)) -1)))

(defclass FixturePreflight [StudyUsageFixture]
  (defn test_usage_and_completed_study_publication_contract [self]
    (for [[board [path report _ _]] [[self.board self.control-study] [self.allowed self.allowed-study]]]
      (.assertEqual self (self.delivered-body (self.publish-context board path))
        (self.summary report)))))

(defclass StudyUsageContext [StudyUsageFixture]
  (defn test_checked_study_review_delivers_only_visible_current_run_finding [self]
    (setv publish (self.publisher))
    (.assertIn self "run_ref" (getattr (inspect.signature publish) "parameters")
      "Let the real study review take an optional run_ref: the opaque public finding reference, not a journal capability")
    (for [[board [path report calls verdicts] selected unrelated include]
          [[self.board self.control-study self.hidden self.control-other False]
           [self.allowed self.allowed-study self.current self.allowed-other True]]]
      (setv options {"run_ref" (str (get selected 3))}
            notices (self.publish-context board path options)
            body (self.delivered-body notices)
            findings (lfor child (cut body 1 None) :if (finding? child) child)
            evidence (lfor child body :if (not (finding? child)) child)
            transcript (.join "\n" notices))
      (.assertEqual self findings (if include [selected] [])
        "Only the existing, readable finding for the selected run may enter the study review")
      (.assertEqual self evidence (list (self.summary report))
        "A usage finding must not alter verified outcomes, losses, or costs")
      (for [private [private-prompt private-reply private-mail
                     (str self.journal-path) (str (get unrelated 3))]]
        (.assertNotIn self private transcript))
      (when (not include)
        (.assertNotIn self (str (get self.hidden 3)) transcript))
      (.assertEqual self (self.publish-context board path options) [] "Replay must not publish twice")
      (print (if include "readable" "unreadable") "recorded calls:" calls "verdicts:" verdicts))
    (setv incomplete (dict (get self.allowed-study 1))
          invalid (/ self.root "incomplete-study.json")
          before (self.received self.allowed self.reviewer self.topic))
    (del (get incomplete "ranking"))
    (.write-text invalid (json.dumps incomplete))
    (with [(self.assertRaises ValueError)]
      (publish invalid self.allowed self.reviewer self.topic (self.grant invalid)
        :run-ref (str (get self.current 3))))
    (.assertEqual self (self.received self.allowed self.reviewer self.topic) before
      "A visible usage finding cannot authorize publication of an unfinished study")))
