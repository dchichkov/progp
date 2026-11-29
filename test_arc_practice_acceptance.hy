(import unittest json subprocess sys sysconfig)
(import importlib.metadata [version])
(import pathlib [Path])
(import arc_agi [Arcade OperationMode])
(import arcengine [GameAction])

(setv ROOT (Path.cwd))
(setv CACHE (/ (Path (sysconfig.get_path "purelib")) "arc_practice_environments"))
(setv GAMES {"ar25" #( "ar25-0c556536" 8) "bp35" #( "bp35-0a0ad940" 9) "ft09" #( "ft09-0d8bbf25" 6) "ls20" #( "ls20-9607627b" 7) "vc33" #( "vc33-5430563c" 7)})
(setv LIMIT 32)

(defn open-game [game-id]
  (setv arcade (Arcade :operation_mode OperationMode.OFFLINE :environments_dir (str CACHE)))
  #((.make arcade game-id) arcade))

(defn assert-frame [case frame short-id]
  (setv [raw-id total] (get GAMES short-id))
  (.assertIsNotNone case frame)
  (.assertEqual case frame.game_id raw-id)
  (.assertEqual case frame.win_levels total)
  (.assertTrue case (<= 0 frame.levels_completed total))
  (.assertIn case frame.state.name ["NOT_FINISHED" "GAME_OVER" "WIN"]))

(defn replay-step [case env frame action-id payload]
  (.assertIsInstance case action-id int)
  (.assertIn case action-id frame.available_actions)
  (.assertIsInstance case payload dict)
  (.step env (GameAction.from_id action-id) :data payload))

(defclass FixturePreflight [unittest.TestCase]
  (defn test_official_cache_reset_and_step [self]
    (.assertEqual self (version "arc-agi") "0.9.10")
    (.assertTrue self (.is_dir CACHE) (str CACHE))
    (for [short-id GAMES]
      (with [(.subTest self :game short-id)]
        (setv [env arcade] (open-game short-id))
        (.assertIsNotNone self env)
        (setv frame (.reset env))
        (assert-frame self frame short-id)
        (.assertEqual self frame.levels_completed 0)
        (.assertTrue self frame.available_actions)
        (setv action-id (get (list frame.available_actions) 0))
        (setv payload (if (= action-id 6) {"x" 32 "y" 32} {}))
        (assert-frame self (replay-step self env frame action-id payload) short-id)))))

(defclass PracticeAcceptance [unittest.TestCase]
  (defn test_fresh_bounded_logs_match_official_sdk [self]
    "CLI contract: --game all --max-steps N --environments-dir PATH emits one JSON object on stdout with a games map keyed by short ID. Each report has game_id, levels_completed, win_levels, state, step_count and events. Events are reset records with kind=reset or step records with kind=step, action_id and data. The first event is a reset; the cap is per game and includes steps before later resets."
    (setv cli (/ ROOT "arc_practice.py"))
    (.assertTrue self (.is_file cli) "Missing root-level arc_practice.py CLI")
    (setv run (subprocess.run [(str (/ (Path (sysconfig.get_path "scripts")) "python3")) (str cli) "--game" "all" "--max-steps" (str LIMIT) "--environments-dir" (str CACHE)] :cwd (str ROOT) :capture_output True :text True :timeout 120))
    (.assertGreaterEqual self run.returncode 0 run.stderr)
    (try
      (setv result (json.loads run.stdout))
      (except [exc json.JSONDecodeError]
        (.fail self (+ "Expected a JSON replay report: " (str exc) "\n" run.stderr))))
    (.assertIsInstance self result dict)
    (.assertIn self "games" result)
    (setv reports (get result "games"))
    (.assertIsInstance self reports dict)
    (.assertEqual self (set reports) (set GAMES))
    (setv all-won True)
    (for [short-id GAMES]
      (setv report (get reports short-id))
      (.assertIsInstance self report dict)
      (for [key ["events" "game_id" "levels_completed" "win_levels" "state" "step_count"]]
        (.assertIn self key report short-id))
      (setv events (get report "events"))
      (.assertIsInstance self events list)
      (.assertTrue self events short-id)
      (setv [env arcade] (open-game short-id))
      (.assertIsNotNone self env)
      (setv frame None steps 0)
      (for [[index event] (enumerate events)]
        (.assertIsInstance self event dict)
        (setv kind (.get event "kind"))
        (when (= index 0) (.assertEqual self kind "reset" short-id))
        (if (= kind "reset")
          (setv frame (.reset env))
          (do
            (.assertEqual self kind "step" short-id)
            (.assertIn self "action_id" event)
            (.assertIn self "data" event)
            (.assertLess self steps LIMIT short-id)
            (setv frame (replay-step self env frame (get event "action_id") (get event "data")))
            (+= steps 1)))
        (assert-frame self frame short-id))
      (.assertGreater self steps 0 short-id)
      (.assertEqual self (get report "step_count") steps short-id)
      (.assertEqual self (get report "game_id") frame.game_id short-id)
      (.assertEqual self (get report "levels_completed") frame.levels_completed short-id)
      (.assertEqual self (get report "win_levels") frame.win_levels short-id)
      (.assertEqual self (get report "state") frame.state.name short-id)
      (setv all-won (and all-won (= frame.state.name "WIN"))))
    (.assertEqual self (= run.returncode 0) all-won run.stderr)
    (.assertTrue self (.is_file (/ ROOT "doc" "arc-agi-3-practice.md")) "Missing practice guide")))
