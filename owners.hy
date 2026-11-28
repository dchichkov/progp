"Read the pinned ownership table as data and resolve the recipients of a change."
(import hy re)
(import hy.models [Expression String])
(import abstract.mail [matches?])

(defn owner-address [value]
  (when (not (and (isinstance value str)
                  (re.fullmatch r"[a-z0-9][a-z0-9._+-]*@[a-z0-9][a-z0-9.-]*" value)))
    (raise (ValueError f"Invalid review agent address: {value}")))
  (str value))

(defn read-owners [source]
  ;; Only ordinary strings, comments, parentheses, path and _ reach the reader.
  (when (not (re.fullmatch #[[(?:\s|;[^\n]*(?:\n|\Z)|\(|\)|path|_|"(?:[^"\\\n]|\\["\\])*")*]] source))
    (raise (ValueError "Expected a literal OWNERS.arti table.")))
  (try (setv [rules] (list (hy.read-many source)))
       (except [error [ValueError hy.errors.HySyntaxError]]
         (raise (ValueError "Expected one OWNERS.arti table.") :from error)))
  (when (not (and (isinstance rules Expression) rules))
    (raise (ValueError "Expected a nonempty OWNERS.arti table.")))
  (for [[i row] (enumerate rules)]
    (when (not (and (isinstance row Expression) (>= (len row) 2)))
      (raise (ValueError "An ownership rule needs a pattern and agent addresses.")))
    (setv [pattern #* actors] row)
    (when (not (if (= i (- (len rules) 1)) (= pattern '_)
                   (and (matches? '(path _) pattern) (isinstance (get pattern 1) String))))
      (raise (ValueError "Use (path \"repo/path\") rules followed by a final _ default.")))
    (for [actor actors]
      (when (not (isinstance actor String)) (raise (ValueError "Quote owner addresses.")))
      (owner-address (str actor))))
  rules)

(defn owners [rules path]
  (setv subject (hy.as-model `(path ~path)))
  (next (gfor [pattern #* actors] rules :if (matches? pattern subject) (list (map str actors)))))

(defn review-routes [rules paths]
  (setv routes {})
  (for [path (sorted (set paths)) actor (dict.fromkeys (owners rules path))]
    (.append (.setdefault routes actor []) path))
  routes)
