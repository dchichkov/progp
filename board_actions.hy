"The public board forms shared by Desktop and the project planner."
(import hy re)
(import hy.models [Integer String])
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
