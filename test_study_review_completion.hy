(import hy json unittest project_trials)
(import pathlib [Path])
(import tempfile [TemporaryDirectory])
(import mail_store [open-mail subscribe! read-since prepare-turn! turn-notices])

(setv route "(topic research)" topic (hy.read route)
      actor "trial-reviewer@progp.test" reader "research-participant")

(defn final-report []
  (setv tasks (lfor task (cut (project_trials.tasks) 0 2)
                    {"name" (get task "name")
                     "family" (.get task "family" (get task "name"))})
        roles (list project_trials.roles)
        strategies (dfor [i role] (enumerate roles 1) role {"id" (* (str i) 40)})
        rows (lfor task tasks repeat (range 1 3)
                   role (if (% repeat 2) roles (reversed roles))
               {"task" (get task "name") "role" role "repeat" repeat
                "revision" (get strategies role "id") "status" "passed"
                "serial_requests" 1 "public_seconds" 0.25 "seconds" 0.5
                "holdout" {"tests" 2 "passed" True}
                "valid_observed_at_seconds" 0.5}))
  ;; A verification attempt can end without a holdout result.
  (setv (get rows 0 "status") "holdout-failed")
  (del (get rows 0 "holdout") (get rows 0 "valid_observed_at_seconds"))
  {"tasks" tasks "strategies" strategies "repeats" 2 "trials" rows
   "ranking" (project_trials.rank rows tasks) "transfer" {} "seconds" 1.25})

(defclass ReviewFixture [unittest.TestCase]
  (defn make-board [self]
    (setv tmp (TemporaryDirectory) root (.resolve (Path tmp.name)))
    (.addCleanup self tmp.cleanup)
    (setv board (open-mail (/ root "board.sqlite3") "study-completion-fixture"))
    (.addCleanup self board.close)
    (with [board]
      (.executemany board "INSERT INTO members(topic,actor) VALUES (?,?)" [[route actor] [route reader]])
      (subscribe! board reader topic '_))
    #((/ root "report.json") board))

  (defn write-report [self path report]
    (.write-text path (json.dumps report) :encoding "utf-8"))

  (defn publish [self path board]
    (setv publish (getattr project_trials "publish_review" None))
    (.assertTrue self (callable publish) "Expected project_trials.publish_review")
    (publish path board actor topic #((str (.resolve path)) actor route)))

  (defn posts [self board]
    (get (read-since board reader topic 0) 0))

  (defn delivery-counts [self board turn]
    (prepare-turn! board turn reader (fn [#* args] "Research review"))
    #((len (self.posts board)) (len (turn-notices board turn))))

  (defn check-replacement [self earlier final]
    (setv [path board] (self.make-board) rejection None)
    (self.write-report path earlier)
    (try
      (self.publish path board)
      (except [err Exception] (setv rejection err)))
    (.assertEqual self (self.delivery-counts board "before-final") #(0 0)
      "An incomplete or invalid report must not post or notify")
    (when (is-not rejection None)
      (.assertIsInstance self rejection ValueError
        (+ "Expected a clean rejection, got " (repr rejection))))
    ;; Replace only the file contents; both attempts use the original grant.
    (self.write-report path final)
    (self.publish path board)
    (self.publish path board)
    (.assertEqual self (self.delivery-counts board "after-retry") #(1 1))
    (get (hy.read (get (self.posts board) 0)) -1)))

(defclass FixturePreflight [ReviewFixture]
  (defn test_complete_report_and_subscription [self]
    (setv [path board] (self.make-board))
    (self.write-report path (final-report))
    (self.publish path board)
    (.assertEqual self (self.delivery-counts board "control") #(1 1))))

(defclass StudyReviewCompletion [ReviewFixture]
  (defn test_full_grid_before_final_save_does_not_publish [self]
    (setv final (final-report) in-progress (.copy final))
    ;; The producer can save the full grid before adding final metadata.
    (for [marker ["ranking" "transfer" "seconds"]] (.pop in-progress marker))
    (setv body (self.check-replacement in-progress final)
          row (get final "trials" 0) family (get final "tasks" 0 "family")
          pin (get row "revision"))
    (.assertIsInstance self body hy.models.Expression)
    (.assertEqual self (str (get body 0)) "study-review")
    (setv groups (lfor group (cut body 1 None)
                       :if (and (= (str (get group 1)) family) (= (str (get group 2)) pin)) group))
    (.assertEqual self (len groups) 1)
    (setv counts (dfor pair (cut (get groups 0) 3 None) (str (get pair 0)) (get pair 1)))
    (.assertEqual self (.get counts "unverified") (hy.models.Integer 1)))

  (defn test_invalid_trial_cells_do_not_publish [self]
    (setv final (final-report) rows (get final "trials") row (get rows 0)
          tail (cut rows 1 None) missing-repeat (.copy row))
    (.pop missing-repeat "repeat")
    (for [[label trials] [["missing cell" tail]
                          ["extra duplicate" (+ rows [row])]
                          ["duplicate replacing another cell" (+ [row row] (cut rows 2 None))]
                          ["missing repeat" (+ [missing-repeat] tail)]
                          ["non-row" (+ [None] tail)]
                          ["string repeat" (+ [(dict row :repeat "1")] tail)]
                          ["boolean repeat" (+ [(dict row :repeat True)] tail)]
                          ["unknown repeat" (+ [(dict row :repeat 3)] tail)]
                          ["unknown role" (+ [(dict row :role "undeclared-role")] tail)]
                          ["unknown task" (+ [(dict row :task "undeclared-task")] tail)]]]
      (with [(.subTest self :cell label)]
        (self.check-replacement (dict final :trials trials) final)))))