(import hashlib hy json subprocess unittest)
(import contextlib [closing])
(import pathlib [Path])
(import tempfile [TemporaryDirectory])
(import agent_forms [source-of])
(import git_publish [git])
(import mail_store [open-mail send! subscribe!])
(import owners [owners read-owners review-routes])
(import project_fixture [mail-fixture])
(import project_review [board board-file review-run])

(setv policy "(((path \"old file.hy\") \"mail@progp.test\")\n
               ((path \"new file.hy\") \"tools@progp.test\")\n
               (_ \"mail@progp.test\"))")

(defclass OwnerReview [unittest.TestCase]
  (defn test-policy [self]
    (setv rules (read-owners policy))
    (.assertEqual self (owners rules "new file.hy") ["tools@progp.test"])
    (.assertEqual self (review-routes rules ["x" "old file.hy" "x"])
                  {"mail@progp.test" ["old file.hy" "x"]})
    (.assertEqual self (owners (read-owners "(((path \"x\") \"a@x\" \"b@x\") (_ \"c@x\"))") "x")
                  ["a@x" "b@x"])
    (for [bad ["()" "(((_)))" "((_ (send! x)))" "((_ \"bad address\"))"
               "((_ \"a@x\")) ((_ \"b@x\"))" "(((path \"x\") \"a@x\"))"
               "((_ \"a@x\") ((path \"x\") \"b@x\"))"]]
      (with [_ (.subTest self :source bad) _ (.assertRaises self ValueError)] (read-owners bad))))

  (defn test-shared-board-on-pinned-base [self]
    (with [tmp (TemporaryDirectory)]
      (setv dir (.resolve (Path tmp)) root (/ dir "project") out (/ dir "first"))
      (.mkdir root)
      (git root "init" "-q")
      (git root "config" "user.email" "test@example.invalid")
      (git root "config" "user.name" "Test")
      (.write-text (/ root "OWNERS.arti") policy)
      (.write-text (/ root "old file.hy") "(setv x 1)\n")
      (git root "add" ".")
      (git root "commit" "-qm" "Base")
      (setv base (git root "rev-parse" "HEAD"))
      (git root "mv" "old file.hy" "new file.hy")
      (.write-text (/ root "OWNERS.arti") "((_ \"other@progp.test\"))")
      (git root "add" ".")
      (setv patch (subprocess.check-output ["git" "-C" root "diff" "--cached" "--binary"])
            path (/ dir "report.json")
            report {"base" base "status" "passed" "patch_sha256" (.hexdigest (hashlib.sha256 patch))
                    "documents" [] "milestone" {"claim" "Rename a file"} "changed_paths" ["wrong"]
                    "attempts" [{"acceptance" {"tests" 1} "regressions" {"tests" 1}}]}
            mailbox (board-file root "fixture"))
      (.write-bytes (/ dir "change.patch") patch)
      (.write-text path (json.dumps report))
      (with [db (closing (open-mail mailbox "articoder-review-board-v1/fixture"))]
        (with [db]
          (for [actor ["mail@progp.test" "watch@progp.test" "other@progp.test"]]
            (.execute db "INSERT INTO members VALUES (?,?)" [(source-of board) actor]))
          (for [actor ["mail@progp.test" "watch@progp.test"]]
            (subscribe! db actor board '(review-request _ _)))))
      (defn disconnect [p prompt]
        (when (in "(as \"tools@progp.test\")" prompt) (raise (RuntimeError "disconnect")))
        (mail-fixture p prompt))
      (with [(.assertRaisesRegex self ValueError "needs board membership")]
        (review-run root path out "fixture" (fn [#* args] (.fail self "Unadmitted owner")) :strict-members True))
      (with [(.assertRaisesRegex self RuntimeError "disconnect")]
        (review-run root path out "fixture" disconnect))
      (review-run root path out "fixture" mail-fixture)
      (setv result (json.loads (.read-text (/ out "mail-review.json")))
            rid (get result "request_id"))
      (.assertEqual self (get result "owners")
        {"mail@progp.test" ["OWNERS.arti" "old file.hy"] "tools@progp.test" ["new file.hy"]})
      (.assertEqual self (len (get result "board")) 1)
      (.assertEqual self (lfor t (get result "turns") (get t "stage"))
                    ["request" "reply" "acknowledge" "reply" "acknowledge"])
      (for [t (get result "turns") :if (= (get t "stage") "reply")]
        (.assertEqual self (get t "notices") (get result "board")))
      (setv again (/ dir "resumed"))
      (review-run root path again "fixture" (fn [#* args] (.fail self "Repeated model turn")))
      (.assertEqual self result (json.loads (.read-text (/ again "mail-review.json"))))
      (with [db (closing (open-mail mailbox "articoder-review-board-v1/fixture"))]
        (.assertEqual self (.fetchall (.execute db "SELECT actor FROM inbox WHERE message=? ORDER BY actor" [rid]))
                      [#("mail@progp.test") #("tools@progp.test") #("watch@progp.test")])
        (.assertEqual self (.fetchone (.execute db "SELECT count(*) FROM messages WHERE parent=?" [rid])) #(2))
        (with [(.assertRaisesRegex self ValueError "outside this board")]
          (send! db "ungranted" "coder@progp.test" board '(example) :notify ["stranger@progp.test"])))
      ;; A second artifact shares the board, with independent turn keys and transcript.
      (.write-text (/ root "new file.hy") "(setv x 2)\n")
      (git root "add" ".")
      (setv patch (subprocess.check-output ["git" "-C" root "diff" "--cached" "--binary"])
            (get report "patch_sha256") (.hexdigest (hashlib.sha256 patch)) second (/ dir "second"))
      (.write-bytes (/ dir "change.patch") patch)
      (.write-text path (json.dumps report))
      (review-run root path second "fixture" mail-fixture)
      (setv other (json.loads (.read-text (/ second "mail-review.json"))))
      (.assertNotEqual self rid (get other "request_id"))
      (.assertEqual self (len (get other "board")) 1)
      (.assertEqual self (len (get other "turns")) 5))))
