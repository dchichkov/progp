"Symbolic direct mail between the harness and the operator."
(import hy re)
(import hy.models [Expression Integer String])
(import abstract.mail [matches?])
(import programs [compile-form clamp-goal])
(import agent_forms [source-of])
(import mail_store [open-mail send! notice])

(setv harness "harness@progp.test" operator "operator@progp.test" sandbox "sandbox@progp.test"
      claim '(expect (backend-calls (repair already-correct)) 0)
      verdicts ['covered 'missing-test 'unsure])

(defn parse-request [source]
  ;; This small wire grammar admits data only, including quoted hex revision IDs.
  (when (or (> (len source) 256) (not (re.fullmatch #[re[[\sa-z0-9()!"-]+]re] source)))
    (raise (ValueError "Invalid operator request.")))
  (try (setv [form] (list (hy.read-many source)))
       (except [e [ValueError hy.errors.HySyntaxError]] (raise (ValueError "Expected one operator form.") :from e)))
  (cond
    (= form '(sandbox inspect)) form
    (matches? '(sandbox (test clamp _)) form)
      (do (compile-form (get form 1 2) (get clamp-goal :params)) form)
    (and (matches? '(review-request (revision _) _) form)
         (isinstance (get form 1 1) String) (re.fullmatch "[0-9a-f]{7,64}" (get form 1 1))
         (= (get form 2) claim)) form
    (and (matches? '(save-review! _) form) (isinstance (get form 1) Integer) (<= 1 (get form 1) 9223372036854775807)) form
    True (raise (ValueError "Unknown operator request or invalid arguments."))))

(defn open-operator [directory]
  (open-mail (/ directory "operator-mail.sqlite3") "articoder-operator-v1"))

(defn post-request [db key form]
  (setv recipient (if (= (get form 0) 'review-request) operator sandbox))
  (with [db] (send! db (+ key "-request") harness recipient form)))

(defn post-reply [db key parent form]
  (with [db]
    (setv [route] (.fetchone (.execute db "SELECT destination FROM messages WHERE id=?" [parent]))
          actor (hy.read route)
          ident (send! db (+ key "-reply") actor harness form parent))
    (notice [ident actor (source-of harness) (source-of form) parent])))

(defn review-receipt [db ident]
  (setv row (.fetchone (.execute db
    "SELECT q.body, r.body FROM messages r JOIN messages q ON r.parent=q.id
     WHERE r.id=? AND r.sender=? AND r.destination=? AND q.sender=? AND q.destination=?"
    [ident operator (source-of harness) harness (source-of operator)])))
  (when row
    (setv question (parse-request (get row 0)) answer (hy.read (get row 1)))
    (when (and (= (get question 0) 'review-request) (matches? '(review _) answer)
               (in (get answer 1) verdicts))
      (return (source-of (hy.as-model `(review-receipt ~ident ~question ~answer))))))
  (raise (ValueError "Expected the message ID of a completed operator review.")))
