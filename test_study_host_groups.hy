(import hy json unittest project_trials)
(import contextlib [closing])
(import pathlib [Path])
(import tempfile [TemporaryDirectory])
(import mail_store [open-mail read-since subscribe!])
(import test_study_review :as fixture)

(setv families ["offsets" "overlay"]
      hosts ["3b654a0ff4c116295bf01bcc530e7bae11fb555b"
             "c89ee2ad1308f9e638ab92965bf01bb88e41d204"])

(defn setUpModule []
  ;; Reuse the recorded-provider fixture and its independently verified holdouts.
  (fixture.setUpModule))

(defn check-review [case with-host]
  (setv publish (getattr project_trials "publish_review" None))
  (.assertTrue case (callable publish) "Expected the checked study-review publisher")
  (setv recorded (json.loads (.read-text fixture.report-path))
        tasks (get recorded "tasks")
        winners (dfor row (get recorded "trials")
                  :if (= (get row "status") "passed")
                  (get row "task") row))
  (.assertEqual case (len tasks) 2)
  (.assertEqual case (set winners) (set (lfor task tasks (get task "name"))))
  (setv winner (get winners (get tasks 0 "name"))
        pin (get winner "revision")
        strategy (get recorded "strategies" (get winner "role"))
        rows [])
  ;; Replay the verified evidence with both arms using one strategy pin.
  (for [[role host] (zip project_trials.roles hosts) task tasks repeat [1 2]]
    (setv row (dict (get winners (get task "name"))
                    :role role :repeat repeat :revision pin))
    (.pop row "host_commit" None)
    (when with-host (setv (get row "host_commit") host))
    (.append rows row))
  (.assertEqual case (len rows) 8)
  (setv report (dict recorded
    :tasks (lfor [task family] (zip tasks families) (dict task :family family))
    :strategies (dfor role project_trials.roles role strategy)
    :repeats 2 :trials rows))
  (with [tmp (TemporaryDirectory)]
    (setv root (Path tmp) path (/ root "report.json"))
    (.write-text path (json.dumps report) :encoding "utf-8")
    (with [board (closing (open-mail (/ root "board.sqlite3") "study-host-groups"))]
      (with [board]
        (.executemany board "INSERT INTO members(topic,actor) VALUES (?,?)"
          [[fixture.route fixture.actor] [fixture.route fixture.reader]])
        (subscribe! board fixture.reader fixture.topic '_))
      (publish path board fixture.actor fixture.topic
        #((str (.resolve path)) fixture.actor fixture.route))
      (setv posts (get (read-since board fixture.reader fixture.topic 0) 0))
      (.assertEqual case (len posts) 1)
      (setv body (get (hy.read (get posts 0)) -1))))
  (.assertIsInstance case body hy.models.Expression)
  (.assertEqual case (get body 0) 'study-review)
  (setv expected [])
  (for [family families host (if with-host hosts [None])]
    (setv key (lfor part (if with-host [family pin host] [family pin])
                (hy.models.String part))
          count (hy.models.Integer (if with-host 2 4)))
    (.append expected
      `(group ~@key (passed ~count) (failed 0) (unverified 0) (actual-usd unknown))))
  (.assertCountEqual case (list (cut body 1 None)) expected))

(defclass FixturePreflight [unittest.TestCase]
  (defn test_legacy_report_can_be_published_and_read [self]
    (check-review self False)))

(defclass StudyHostGroups [unittest.TestCase]
  (defn test_board_summary_groups_by_host_only_when_recorded [self]
    (check-review self False)
    (check-review self True)))
