(import json os unittest)
(import pathlib [Path])
(import tempfile [TemporaryDirectory])
(import unittest.mock [patch])
(import agent_forms [compile-agent read-agent source-of])
(import chat_agent [respond])
(import chat_capabilities [capabilities])
(import git_publish [git verify-author])
(import list_forms [render-edit])
(import plan_project [project-repository])
(import plan_submission [read-plan])
(import project_agent [ask])
(import project_forms [edits milestone read-response])
(import repo_files [read-file snapshot])
(import test_work [project])
(import work [budget-summary document-view observe])

(defn agent [#* actions]
  (compile-agent (read-agent (source-of `(defagent maintain [repo goal] ~@actions repo)))
                 "keeper@progp.test"))

(defclass WorkLists [unittest.TestCase]
  (defn test-checked-agent-signs-edits-on-its-fork [self]
    (with [tmp (TemporaryDirectory) _ (patch.dict os.environ {"XDG_STATE_HOME" tmp})]
      (setv parent (project-repository (project tmp) "HEAD" (/ (Path tmp) "forks") None)
            child ((get parent :fork) parent)
            add '(push '(item open "Test mail") (todo))
            done '(setf (nth 0 (todo)) (subst 'done 'open (first (todo))))
            copy '(let [last (rest (todo))]
                    (setf (todo) (cons '(item done "Reviewed") last)))
            revise '(setf (subseq (guidelines) 1 2) (list "Run CI." "Review the diff."))
            editor (agent add done copy revise))
      (.assertTrue self (read-plan (source-of `(run-plan ~editor.agent-form (goal "Review" "test_review")))))
      (with [(.assertRaisesRegex self ValueError "writable project fork")] (editor parent "Review"))
      (editor child "Review")
      (setv tip (get child :snapshot :commit) root (get child :snapshot :root))
      (verify-author root tip "keeper@progp.test")
      (.assertEqual self (git root "status" "--porcelain") "")
      (.assertEqual self (observe '(todo 1 1) child) '(todo (item done "Reviewed")))
      (.assertEqual self (observe '(todo 1 1) parent) '(todo (item done "ship")))
      (.assertEqual self (read-file child "GUIDELINES.md") "Keep it small.\nRun CI.\nReview the diff.\n")
      (.assertEqual self (get (budget-summary child) "repairs-left") 3)
      ((agent '(let [removed (pop (todo))] (push removed (todo)))) child "Review")
      (.assertEqual self (observe '(todo 1 1) child) '(todo (item done "Reviewed")))
      (.write-text (/ root "TODO.md") "Local work")
      (with [(.assertRaisesRegex self ValueError "clean fork")] ((agent add) child "Review"))
      (.assertEqual self (.read-text (/ root "TODO.md")) "Local work")))

  (defn test-edit-model-composes-operations-in-one-proposal [self]
    (with [tmp (TemporaryDirectory)]
      (setv root (project tmp) selected {"TODO.md" (.read-text (/ root "TODO.md"))}
            plan (milestone (read-response "(milestone \"Review\" [(todo)] \"Ship\")") (list selected))
            reply "(edits (push '(item open \"New\") (todo))
                          (setf (nth 0 (todo)) '(item done \"New\"))
                          (setf (subseq (todo) 1 2) (list)))")
      (.assertEqual self (get plan "files") ["TODO.md"])
      (setv result (edits (read-response reply :agents True) root selected "test_new.hy"))
      (.assertEqual self (get result "TODO.md") "# Work\n\n- [x] New\n- [ ] verify\n  on a fork\n")
      (for [bad ['(edits (pop (cost))) '(edits (pop (guidelines))) '(edits (setf (nth 9 (todo)) 'x))
                 '(edits (push '(item open "Good") (todo)) (push '(invalid) (todo)))]]
        (with [(.assertRaises self ValueError)] (edits bad root selected "test_new.hy")))
      (.assertEqual self (.read-text (/ root "TODO.md")) (get selected "TODO.md"))))

  (defn test-planner-can-read-the-first-item [self]
    (with [tmp (TemporaryDirectory)]
      (setv prompts [] root (project tmp))
      (defn invoke [_ prompt]
        (.append prompts prompt)
        {"fixture" True "source" (if (= (len prompts) 1) "(subst 'open 'done (first (todo)))" "(review \"Good\" 8)")})
      (ask {:report {"requests" []} :invoke invoke :snapshot (snapshot root)} "review" "Review the backlog." {})
      (setv payload (json.loads (get (.split (get prompts 1) "\n" 2) 2)))
      (.assertEqual self (hy.read (get payload "work")) '(work (item open "ship")))))

  (defn test-layout-and-empty-lists [self]
    (setv source "# A\r\n\r\n* [x] keep\r\n\r\n# B\r\n\r\n1. old\r\n"
          [new _] (render-edit 'todo source 'nth [1] '(item open "changed")))
    (.assertTrue self (.startswith new "# A\r\n\r\n* [x] keep\r\n\r\n# B\r\n\r\n"))
    (.assertEqual self (document-view '(todo) new) '(todo (item done "keep") (item open "changed")))
    (.assertEqual self (render-edit 'todo "" 'pop [] None) ["" None])
    (for [place ['goal 'plan 'step 'budget 'cost]]
      (with [(.assertRaisesRegex self ValueError "Writable places")]
        (agent `(setf (~place) (list)))))
    (with [(.assertRaises self ValueError)] (render-edit 'guidelines "" 'push [] "two\nlines")))

  (defn test-desktop-can-preview-list-operations [self]
    (with [tmp (TemporaryDirectory)]
      (setv root (project tmp))
      (with [_ (patch "chat_inspection.project_root" root) _ (patch "chat_coding.ROOT" root)]
        (defn evaluate [expr]
          (respond None root "work-list-test" expr (+ "(eval " expr ")") [] "fixture" False))
        (.assertIn self "(item done \"ship\")" (evaluate "(first (todo))"))
        (.assertIn self "Measure it." (evaluate "(nth 1 (guidelines))"))
        (.assertIn self "[1 2 3]" (evaluate "(append (list 1) (list 2 3))"))
        (.assertNotIn self "(push " (source-of (capabilities False)))
        (with [(.assertRaises self ValueError)] (evaluate "(pop (todo))"))))))
