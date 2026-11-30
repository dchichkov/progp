"The public board forms shared by Desktop and the project planner."
(import hy re)
(import hy.models [Integer String])
(import uuid [uuid4])
(import agent_forms [source-of])
(import coder_context [digest])
(import project_forms [parts])

(setv board-action-pattern (re.compile r"^\s*\(\s*(?:signal!|tally)(?=[\s)])"))

(defn signal-forms [post writable]
  [`(tally ~post) #* (if writable (lfor mark ["+1" "-1" "+λ"] `(signal! ~post ~mark)) [])])

(defn board-action [root backend actor form event]
  "The host supplies the actor and a stable event for each writable action."
  (import review_board [board-signal! board-tally])
  (setv op (get form 0))
  (cond
    (= op 'tally) (setv [parent] (parts form 'tally 1))
    (= op 'signal!)
    (do (when (is event None) (raise (ValueError "This turn has read-only board access.")))
        (setv [parent mark] (parts form 'signal! 2))
        (when (not (and (isinstance mark String) (in (str mark) ["+1" "-1" "+λ"])))
          (raise (ValueError "Use a signal string: \"+1\", \"-1\" or \"+λ\"."))))
    True (raise (ValueError "Expected (tally post) or (signal! post mark).")))
  (when (not (and (isinstance parent Integer) (<= 1 parent 9223372036854775807)))
    (raise (ValueError "Use a positive board post ID.")))
  (if (= op 'tally)
    (board-tally root backend actor (int parent) event)
    (board-signal! root backend actor (int parent) (str mark) event)))

(setv planner-board-limit 4)

(defn planner-board-turn [root backend actor report phase persist]
  "Reopen a bounded sequence of board forms. Each accepted form has a stable slot."
  (setv run-id (.get report "board_run_id") restored [] used 0 latest None)
  (defn slot [i]
    (+ "project-signal/" (digest (source-of (hy.as-model [run-id actor phase i])))))
  (defn recheck [receipt]
    (setv form (hy.read (get receipt "action")))
    (board-action root backend actor `(tally ~(get form 1)) None))
  (defn observation [receipt]
    (| {"remaining_actions" (- planner-board-limit used)}
       (if receipt {"action" (get receipt "action") "tally" (get receipt "tally")} {})))
  (when run-id
    (import review_board [board-signal-receipt])
    (setv by-event (dfor receipt (.get report "board_actions" []) (get receipt "event") receipt))
    (for [i (range planner-board-limit)]
      (setv event (slot i) receipt (.get by-event event))
      (when (is receipt None)
        ;; A vote can be durable before its local report is saved.
        (try (setv receipt (board-signal-receipt root backend actor event))
             (except [ValueError] (break)))
        (when (is receipt None) (break))
        (when (in "action" receipt)
          (.append (.setdefault report "board_actions" []) receipt)
          (when persist (persist report))))
      (+= used 1)
      (when (in "action" receipt) (.append restored receipt)))
    (for [receipt (reversed restored)]
      (try (recheck receipt) (setv latest receipt) (break)
           (except [ValueError] (continue)))))
  (defn perform [form]
    (nonlocal run-id used)
    (setv action (source-of form)
          prior (next (gfor r restored :if (= (get r "action") action) r) None))
    (when prior
      (recheck prior)
      (.remove restored prior)
      (return (observation prior)))
    (when (>= used planner-board-limit) (raise (ValueError "No board actions remain for this planning turn.")))
    (when (and persist (is run-id None))
      (setv run-id (. (uuid4) hex))
      (persist (| report {"board_run_id" run-id}))
      (setv (get report "board_run_id") run-id))
    (setv event (slot used)
          tally (board-action root backend actor form (when persist event))
          receipt {"actor" actor "event" event "action" action "tally" (source-of tally)})
    (.append (.setdefault report "board_actions" []) receipt)
    (when persist (persist report))
    (when (= (get form 0) 'signal!) (.clear restored))
    (+= used 1)
    (observation receipt))
  #((when used (observation latest)) perform))
