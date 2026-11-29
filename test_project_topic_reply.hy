(import hy os subprocess unittest)
(import contextlib [closing contextmanager])
(import pathlib [Path])
(import tempfile [TemporaryDirectory])
(import unittest.mock [patch])
(import agent_forms [source-of])
(import identity [acting open-inbox principal private-mail])
(import mail_store [notice open-mail send!])
(import project_agent [experiment])
(import project_fixture [check-fixture])
(import review_board [board board-file board-identity board-page desktop-reader])

(setv worker "worker@progp.test"
      host "maintainer@progp.test"
      other-topic '(topic "patches@progp.test" another-review)
      public-body '(reply "The pinned fixture now returns 2.")
      rejected-body '(reply "This text must not be published.")
      private-marker "private-maintainer-note-9b41"
      stop "topic fixture reached the repair request"
      old-source "(defn value [] 1)"
      new-source "(defn value [] 2)"
      acceptance-source (+ "(import unittest)\n(import topic_fixture_value [value])\n"
                           "(defclass RepairedValue [unittest.TestCase]\n"
                           "  (defn test_value_is_two [self] (.assertEqual self (value) 2)))\n"))

(defn git [root #* args]
  (.strip (subprocess.check-output ["git" "-C" (str root) #* args] :text True :stderr subprocess.STDOUT)))

(defn render [form] (source-of (hy.as-model form)))

(defn [contextmanager] fixture []
  (with [tmp (TemporaryDirectory)]
    (setv folder (Path tmp) root (/ folder "repo"))
    (with [_ (patch.dict os.environ {"XDG_STATE_HOME" (str (/ folder "state"))})]
      (.mkdir root)
      (git root "init" "--quiet")
      (.write-text (/ root "README.md") "Repair the fixture value from 1 to 2.\n")
      (.write-text (/ root "topic_fixture_value.hy") (+ old-source "\n"))
      (.write-text (/ root "test_topic_fixture_base.hy") "(import unittest topic_fixture_value) (defclass Base [unittest.TestCase] (defn test_value_type [self] (.assertIsInstance self (topic_fixture_value.value) int)))\n")
      (git root "add" ".")
      (git root "-c" "user.name=Fixture" "-c" "user.email=maintainer@progp.test" "commit" "--quiet" "-m" "Pin topic reply fixture")
      (setv base (git root "rev-parse" "HEAD") path (board-file root "fixture"))
      (with [db (closing (open-mail path (board-identity "fixture")))]
        (with [db]
          (for [topic [board other-topic] actor [worker host]]
            (.execute db "INSERT INTO members(topic,actor) VALUES (?,?)" [(source-of topic) actor]))
          (.execute db "INSERT INTO members(topic,actor) VALUES (?,?)" [(source-of board) desktop-reader])
          (setv parent (send! db "review-rfc" host board '(rfc "Set the fixture value to 2."))
                other-parent (send! db "other-rfc" host other-topic '(rfc "Unrelated review.")))))
      (setv author (principal host "fixture") recipient (principal worker "fixture"))
      (with [_ (acting author) db (closing (open-inbox author))]
        (with [db]
          (send! db "private-fixture-note" host worker (hy.as-model `(note ~private-marker)))))
      (yield #(folder root base path parent other-parent recipient)))))

(defn strings [value]
  (cond
    (isinstance value str) [value]
    (isinstance value dict) (strings (list (.values value)))
    (isinstance value #(list tuple)) (lfor part value s (strings part) s)
    True []))

(defn run-coder [folder root base name [parent None] [body None]]
  (setv prompts [] sent [] repair-requests [])
  (defn invoke [policy prompt]
    (setv request (.join "\n" (strings [policy prompt])))
    {"fixture" True
     "source" (cond
       (in "Return (milestone" request)
       "(milestone \"Return the corrected fixture value\" [\"topic_fixture_value.hy\"] \"Keep the value stable\")"
       (in "Return (acceptance" request)
       (do
         (.append prompts request)
         (if (and (is-not parent None) (not sent))
           (do
             (setv form (render `(send! ~board (quote ~body) :in-reply-to ~parent)))
             (.append sent form)
             form)
           (render `(acceptance "test_repaired_topic_fixture_value.hy" ~acceptance-source))))
       True
       (do
         (.append repair-requests request)
         (when (is parent None) (raise (RuntimeError stop)))
         (render `(edits (replace "topic_fixture_value.hy" ~old-source ~new-source)))))})
  (setv report None)
  (with [_ (patch "project_agent.check_project" :side-effect check-fixture)]
    (try
      (setv report (experiment root base ["README.md"] "Repair the pinned fixture value" invoke
                               (/ folder name) :actor worker :backend "fixture"))
      (except [error RuntimeError]
        (unless (and (is parent None) (= (str error) stop)) (raise)))))
  #(report prompts sent repair-requests))

(defn probe [case values]
  (setv [folder root base _ parent other-parent recipient] values
        [report prompts sent repairs] (run-coder folder root base "probe")
        page (board-page root "fixture" desktop-reader board))
  (.assertNotEqual case parent other-parent)
  (.assertEqual case (int (get page 3 1)) parent)
  (.assertIn case private-marker (repr (private-mail recipient)))
  (.assertTrue case prompts (str report))
  (.assertTrue case repairs (str report))
  (.assertFalse case sent)
  (get prompts 0))

(defclass FixturePreflight [unittest.TestCase]
  (defn test_pinned_repair_and_seeded_board [self]
    (with [values (fixture)]
      (probe self values))))

(defclass ProjectTopicReply [unittest.TestCase]
  (defn test_coder_publishes_only_a_reply_to_its_shared_topic [self]
    (with [values (fixture)]
      (setv [folder root base path parent other-parent recipient] values
            prompt (probe self values))
      (.assertRegex self prompt r"(?s)\(send!\s+.{1,160}?:in-reply-to\s+"
                    "The normal coder prompt must advertise a Lisp form for replying on a shared topic")
      (.assertIn self (source-of board) prompt "The coder must be told which shared topic it can use")
      (setv [report _ sent _] (run-coder folder root base "public-reply" parent public-body))
      (.assertEqual self (len sent) 1)
      (.assertIsInstance self report dict)
      (.assertEqual self (.get report "status") "passed" (str report))
      (setv page (board-page root "fixture" desktop-reader board parent)
            posts (cut (get page 2) 1 None))
      (.assertEqual self (len posts) 1 (str page))
      (setv post (get posts 0))
      (.assertEqual self post
                    (hy.read (notice #((int (get post 1)) worker (source-of board) (source-of public-body) parent))))
      (setv [rejected _ bad-sends _] (run-coder folder root base "cross-topic-reply" other-parent rejected-body))
      (.assertEqual self (len bad-sends) 1)
      (.assertIsInstance self rejected dict)
      (when (!= (.get rejected "status") "passed")
        (.assertRegex self (str (.get rejected "error" ""))
          r"(?is)(parent|thread|reply).{0,160}(topic|route|board|destination)|(topic|route|board|destination).{0,160}(parent|thread|reply)"))
      (.assertEqual self (board-page root "fixture" desktop-reader board parent) page)
      (with [db (closing (open-mail path (board-identity "fixture")))]
        (.assertEqual self (.fetchone (.execute db "SELECT count(*) FROM messages")) #(3)))
      (.assertIn self private-marker (repr (private-mail recipient)))
      (for [who [recipient (principal host "fixture")]]
        (setv inbox (repr (private-mail who)))
        (.assertNotIn self (str (get public-body 1)) inbox)
        (.assertNotIn self (str (get rejected-body 1)) inbox)))))
