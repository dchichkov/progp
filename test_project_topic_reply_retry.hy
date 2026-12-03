(import re sqlite3 unittest)
(import subscription [SubscriptionTimeout])
(import contextlib [closing])
(import unittest.mock [patch])
(import agent_forms [source-of])
(import mail_store [open-mail subscribe!])
(import project_agent [ProjectContextError experiment])
(import project_fixture [check-fixture])
(import review_board [board board-identity desktop-reader])
(import test_project_topic_reply [fixture strings render worker public-body rejected-body old-source new-source acceptance-source])

(setv send-limit 6)

(defn board-state [path]
  (with [db (closing (open-mail path (board-identity "fixture")))]
    #((list (.execute db "SELECT id,sender,destination,body,parent,event FROM messages ORDER BY id"))
      (list (.execute db "SELECT actor,message FROM inbox ORDER BY actor,message")))))

(defn prompt-receipt [value]
  (cond
    (isinstance value dict)
    (if (in "topic_reply" value)
      (get value "topic_reply")
      (prompt-receipt (list (.values value))))
    (isinstance value #(list tuple))
    (do
      (for [part value]
        (setv found (prompt-receipt part))
        (when (is-not found None) (return found)))
      None)
    (isinstance value str)
    (do
      (setv match (re.search r"\btopic_reply[^\w:]*:\s*\{([^{}]*)\}" value))
      (when match
        (dfor [key ident] (re.findall r"\b(id|parent)[^\w:]*:\s*(\d+)" (.group match 1))
          key (int ident))))
    True None))

(defn drive [values mode]
  (setv [folder root base path parent _other _recipient] values
        original (render `(send! ~board (quote ~public-body) :in-reply-to ~parent))
        changed (render `(send! ~board (quote ~rejected-body) :in-reply-to ~parent))
        replies (cond
                  (in mode ["preflight" "timeout"]) [original]
                  (= mode "replay") [original original]
                  (= mode "changed") [original changed]
                  True (* [original] send-limit))
        turns [] repairs [])
  (with [db (closing (open-mail path (board-identity "fixture")))]
    (with [db]
      (subscribe! db desktop-reader board '_)))
  (defn invoke [policy prompt]
    (setv request (.join "\n" (strings [policy prompt])))
    {"fixture" True
     "source" (cond
       (in "Return (milestone" request)
       "(milestone \"Return the corrected fixture value\" [\"topic_fixture_value.hy\"] \"Keep the value stable\")"
       (in "Return (acceptance" request)
       (do
         (setv index (len turns))
         (.append turns #((prompt-receipt [policy prompt]) (board-state path)))
         (when (and (= mode "timeout") (= index 1)) (raise (SubscriptionTimeout "No completed reply.")))
         (if (< index (len replies))
           (get replies index)
           (render `(acceptance "test_repaired_topic_fixture_value.hy" ~acceptance-source))))
       True
       (do
         (.append repairs request)
         (render `(edits (replace "topic_fixture_value.hy" ~old-source ~new-source)))))})
  (with [_ (patch "project_agent.check_project" :side-effect check-fixture)]
    (try
      (setv report (experiment root base ["README.md"] "Repair the pinned fixture value" invoke
                               (/ folder mode) :actor worker :backend "fixture"))
      (except [error ProjectContextError] (setv report error))))
  #(report turns repairs (board-state path)))

(defn first-delivery [case turns parent]
  (.assertGreaterEqual case (len turns) 2 "The first send must return control to the fixture provider")
  (setv [_ [before-rows before-notices]] (get turns 0)
        [receipt after-first] (get turns 1)
        [rows notifications] after-first)
  (.assertEqual case (len rows) (+ (len before-rows) 1))
  (.assertEqual case (cut rows 0 -1) before-rows)
  (setv [ident sender route body reply-parent _event] (get rows -1))
  (.assertEqual case #(sender route body reply-parent)
                    #(worker (source-of board) (source-of public-body) parent))
  (.assertNotIn case #(desktop-reader ident) before-notices)
  (.assertIn case #(desktop-reader ident) notifications)
  (.assertEqual case receipt {"id" ident "parent" parent} "The first provider response must carry the stored receipt")
  #(receipt after-first))

(defn finished [case report repairs]
  (.assertIsInstance case report dict (str report))
  (.assertTrue case repairs "The real coder must request the fixture edit")
  (.assertEqual case (.get report "status") "passed" (str report)))

(defclass FixturePreflight [unittest.TestCase]
  (defn test_single_send_and_real_repair [self]
    (with [values (fixture)]
      (setv [report turns repairs final-state] (drive values "preflight")
            [_ after-first] (first-delivery self turns (get values 4)))
      (.assertEqual self final-state after-first)
      (finished self report repairs))))

(defclass ProjectTopicReplyRetry [unittest.TestCase]
  (defn test-resume-after-delivery-preserves-the-receipt-and-baseline [self]
    (with [values (fixture)]
      (setv [report turns repairs final-state] (drive values "timeout")
            [_ after-first] (first-delivery self turns (get values 4)))
      (finished self report repairs)
      (.assertEqual self (get turns 1) (get turns 2))
      (.assertEqual self after-first final-state)
      (with [db (closing (sqlite3.connect (/ (get values 0) "timeout" "activity.sqlite3")))]
        (.assertEqual self (.fetchone (.execute db "SELECT COUNT(*) FROM project_checks WHERE stage='baseline-ci'")) #(1)))))

  (defn test_identical_send_replays_receipt_and_finishes_repair [self]
    (with [values (fixture)]
      (setv [report turns repairs final-state] (drive values "replay")
            [receipt after-first] (first-delivery self turns (get values 4)))
      (.assertGreaterEqual self (len turns) 3
        (+ "An identical reply retry must return the existing receipt to the provider: " (str report)))
      (setv [replayed after-replay] (get turns 2))
      (.assertEqual self replayed receipt "Replay must carry the same message ID and parent")
      (.assertEqual self after-replay after-first "Replay must add neither a post nor an inbox notification")
      (.assertEqual self final-state after-first)
      (finished self report repairs)))

  (defn test_changed_retry_leaves_first_delivery_intact [self]
    (with [values (fixture)]
      (setv [_report turns _repairs final-state] (drive values "changed")
            [_receipt after-first] (first-delivery self turns (get values 4)))
      (.assertEqual self final-state after-first "A different body in the same reply slot must not change the first event or its notifications")))

  (defn test_repeated_sends_stop_before_fixture_fallback [self]
    (with [values (fixture)]
      (setv [_report turns _repairs final-state] (drive values "flood")
            [_receipt after-first] (first-delivery self turns (get values 4)))
      (.assertLessEqual self (len turns) send-limit
        "The coder must bound repeated sends without relying on the provider to switch to acceptance")
      (.assertEqual self final-state after-first))))
