(import hy unittest)
(import mail [mailbox matches? read-since send! subscribe! where])
(import prog [prog])
(import self_edit [seed shift])

(defclass MailTests [unittest.TestCase]
  (defn test-a-post-becomes-a-goal [self]
    (setv board (mailbox '(topic "patches@progp.test" goals))
          goals (where board '(goal (at _ _)))
          private (mailbox '(direct "dev@progp.test" "coder@progp.test")))
    (with [turn (subscribe! goals)]
      (send! board "dev@progp.test" '(update "Build is green"))
      (setv request (send! board "dev@progp.test" '(goal (at 3 5))))
      (setv [notice] (get turn :notices)
            [_ [_ x target]] (get notice -1))
      (defn judge [form] (or (- target ((hy.eval form) x)) None))
      (setv fixed (prog seed judge shift 1)
            reply (send! private "coder@progp.test" `(candidate ~fixed) :in-reply-to request))
      (.assertEqual self fixed '(fn [x] (+ x 2)))
      (setv [[answer] _] (read-since (where private '_) 0))
      (.assertEqual self answer `(notice ~reply :from "coder@progp.test" :in-reply-to ~request
                                         :body (candidate ~fixed)))
      (.assertEqual self (len (get (read-since (where board '_) 0) 0)) 2)))

  (defn test-push-and-replay-agree-across-disconnect [self]
    (setv box (mailbox '(topic "patches@progp.test" review))
          requests (where box '(review-request (revision _))))
    (send! box "dev" '(review-request (revision "old")))
    (with [first (subscribe! requests)]
      (.assertEqual self (get first :notices) [])
      (send! box "coder" '(review-request (revision "a")))
      (send! box "coder" '(review-request (revision "a" "b")))
      (setv saved (get first :cursor))
      (.assertEqual self saved 3))
    (send! box "coder" '(review-request (revision "b")))
    (with [next-turn (subscribe! requests saved)]
      (send! box "coder" '(update "done"))
      (.assertEqual self (len (get first :notices)) 1)
      (.assertEqual self (lfor n (get next-turn :notices) (get n -1))
                    ['(review-request (revision "b"))])
      (.assertEqual self [(get next-turn :notices) (get next-turn :cursor)] (read-since requests saved))
      (.assertEqual self (read-since requests (get next-turn :cursor)) [[] 5])))

  (defn test-patterns-match-structure [self]
    (.assertTrue self (matches? '(review _) '(review (revision "a"))))
    (.assertFalse self (matches? '(review _) '[review "a"]))
    (.assertFalse self (matches? '(review "_") '(review "a")))
    (setv box (mailbox "dev@progp.test"))
    (with [turn (subscribe! (where box "ping"))]
      (send! box "coder" "ping")
      (.assertEqual self (len (get turn :notices)) 1))))

(when (= __name__ "__main__") (unittest.main))
