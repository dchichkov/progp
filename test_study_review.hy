(import hy json os unittest project_trials)
(import pathlib [Path])
(import tempfile [TemporaryDirectory])
(import unittest.mock [patch])
(import project_fixture [check-fixture])
(import test_family_transfer [checked-store run-trials])
(import mail_store [open-mail send! subscribe! read-since prepare-turn! turn-notices])

(setv route "(topic research)" topic (hy.read route)
      actor "trial-reviewer@progp.test" reader "research-participant"
      secret "private correspondence: not study evidence")

(defn setUpModule []
  (global report-path)
  (setv tmp (TemporaryDirectory) root (.resolve (Path tmp.name)) out (/ root "study"))
  (unittest.addModuleCleanup tmp.cleanup)
  ;; checked-store runs evolution as well as the inner project agent. Use the
  ;; native fixture checker at every import site, including the evolution CLI.
  (with [_ (patch.dict os.environ {"XDG_STATE_HOME" (str (/ root "state"))
                                   "GIT_CONFIG_GLOBAL" (str (/ root "empty-git-config"))
                                   "GIT_CONFIG_NOSYSTEM" "1"})
         _ (patch.dict project_trials.policy {})
         _ (patch "project_ci.check_project" :side-effect check-fixture)
         _ (patch "project_agent.check_project" :side-effect check-fixture)
         _ (patch "harness_evolution.check_project" :side-effect check-fixture :create True)
         _ (patch "project_trials.check_project" :side-effect check-fixture)]
    (setv store (checked-store (unittest.TestCase) root))
    ;; Reuse the native losing repairs, not copied or reconstructed result rows.
    ;; Collect two independent provider queues; study reverses roles on repeat 2.
    (with [_ (patch.object project_trials "study" :new (fn [s o n factory] factory))]
      (setv first-run (run-trials store out True) second-run (run-trials store out True)))
    (setv providers [])
    (for [task (project_trials.tasks)]
      (.extend providers (lfor role project_trials.roles (first-run)))
      (.extend providers (reversed (lfor role project_trials.roles (second-run)))))
    (setv queue (iter providers))
    (project_trials.study store out 2 (fn [] (next queue))))
  (setv report-path (/ out "report.json")))

(defclass BoardCase [unittest.TestCase]
  (defn setUp [self]
    (.assertTrue self (.is-file report-path) "Expected a completed study report")
    (setv self.report (json.loads (.read-text report-path)) tmp (TemporaryDirectory))
    (.addCleanup self tmp.cleanup)
    (setv self.board (open-mail (/ (Path tmp.name) "board.sqlite3") "study-review-fixture"))
    (.addCleanup self self.board.close)
    (with [self.board]
      (.executemany self.board "INSERT INTO members(topic,actor) VALUES (?,?)" [[route actor] [route reader]])
      (subscribe! self.board reader topic '_)
      (send! self.board "private-event" reader actor (hy.models.String secret))))

  (defn posts [self] (get (read-since self.board reader topic 0) 0))
  (defn notices [self turn]
    (prepare-turn! self.board turn reader (fn [#* args] "Research review"))
    (turn-notices self.board turn))
  (defn grant [self] #((str (.resolve report-path)) actor route))
  (defn publisher [self]
    (setv publish (getattr project_trials "publish_review" None))
    (.assertTrue self (callable publish) "Missing project_trials.publish_review(report_path, board, actor, topic, grant)")
    publish)
  (defn publish [self]
    (setv publish (self.publisher))
    (publish report-path self.board actor topic (self.grant)))

  (defn expected [self]
    (setv families (dfor task (get self.report "tasks") (get task "name") (get task "family")) counts {})
    (for [row (get self.report "trials")]
      (setv pin (get self.report "strategies" (get row "role") "id")
            key #((get families (get row "task")) (str pin))
            tally (.setdefault counts key [0 0 0]) h (.get row "holdout" {})
            status (get row "status"))
      (.assertEqual self (get row "revision") pin)
      (setv slot (cond (and (= status "passed") (= (.get h "tests") 2) (is (.get h "passed") True)) 0
                       (and (= status "holdout-failed") (= (.get h "tests") 2) (is (.get h "passed") False)) 1
                       True 2))
      (+= (get tally slot) 1))
    counts)

  (defn check-summary [self]
    (setv posts (self.posts))
    (.assertEqual self (len posts) 1)
    (setv text (get posts 0))
    (for [private [secret (str report-path.parent) (get self.report "store") "private-holdout-diagnostic"]]
      (.assertNotIn self private text))
    (setv body (get (hy.read text) -1))
    (.assertIsInstance self body hy.models.Expression)
    (.assertGreater self (len body) 1)
    (.assertEqual self (str (get body 0)) "study-review")
    (setv found {})
    (for [group (cut body 1 None)]
      (.assertIsInstance self group hy.models.Expression)
      (.assertGreaterEqual self (len group) 6)
      (.assertEqual self (str (get group 0)) "group")
      (setv key #((str (get group 1)) (str (get group 2))) fields {})
      (.assertNotIn self key found)
      (for [pair (cut group 3 None)]
        (.assertIsInstance self pair hy.models.Expression)
        (.assertEqual self (len pair) 2)
        (setv label (str (get pair 0)))
        (.assertIn self label ["passed" "failed" "unverified" "actual-usd"])
        (.assertNotIn self label fields)
        (setv (get fields label) (get pair 1)))
      (.assertEqual self (str (.get fields "actual-usd" "unknown")) "unknown" "No provider supplied a billing amount")
      (setv tally [])
      (for [label ["passed" "failed" "unverified"]]
        (.assertIsInstance self (.get fields label) hy.models.Integer)
        (.append tally (int (get fields label))))
      (setv (get found key) tally))
    (.assertEqual self found (self.expected))))

(defclass FixturePreflight [BoardCase]
  (defn test_completed_evidence_and_subscription [self]
    (setv rows (get self.report "trials"))
    (.assertEqual self (len rows) 8)
    (.assertEqual self (sorted (.values (self.expected))) [[0 2 0] [0 2 0] [2 0 0] [2 0 0]])
    (for [task (get self.report "tasks") role project_trials.roles]
      (setv pair (lfor row rows :if (and (= (get task "name") (get row "task")) (= role (get row "role"))) row))
      (.assertEqual self (sorted (lfor row pair (get row "repeat"))) [1 2]))
    (for [row rows]
      (when (= (get row "status") "passed") (.assertIn self "valid_observed_at_seconds" row)))
    (with [self.board] (send! self.board "control" actor topic '(control)))
    (.assertEqual self (len (self.posts)) 1)
    (.assertEqual self (get (hy.read (get (self.posts) 0)) -1) '(control))
    (.assertEqual self (len (self.notices "control-turn")) 1)))

(defclass StudyPublication [BoardCase]
  (defn test_verified_groups_survive_retry [self]
    (self.publish)
    (self.publish)
    (self.check-summary)
    (.assertEqual self (len (self.notices "after-retry")) 1))

  (defn test_missing_verification_and_nonreceipt_cost [self]
    (self.publisher)
    (.addCleanup self report-path.write_bytes (.read-bytes report-path))
    (setv row (next (gfor r (get self.report "trials") :if (= (get r "status") "holdout-failed") r)))
    (.pop row "holdout")
    (setv (get row "error") "private-holdout-diagnostic" (get row "actual_usd") 987.65)
    (.write-text report-path (json.dumps self.report))
    (self.publish)
    (self.check-summary))

  (defn test_scope_at_publication [self]
    (setv publish (self.publisher) [path who where] (self.grant))
    (for [[i grant] (enumerate [#((+ path ".other") who where) #(path reader where) #(path who "(topic elsewhere)") (self.grant)])]
      (when (= i 3)
        (with [self.board] (.execute self.board "DELETE FROM members WHERE topic=? AND actor=?" [route actor])))
      (try (publish report-path self.board actor topic grant)
           (except [[PermissionError ValueError]] None))
      (.assertEqual self (len (self.posts)) 0 (str grant))
      (.assertEqual self (len (self.notices (+ "denied-" (str i)))) 0 (str grant)))))