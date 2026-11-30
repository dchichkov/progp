"Executable examples shared by the Desktop turn and (inspect harness)."
(import hy os sys)
(import review_board [board])
(import board_actions [signal-forms])
(import plan_submission [interface])
(import list_forms [reads :as list-reads])
(import work [examples :as work-forms])

(defn capabilities [writable]
  (hy.as-model
    `(capabilities
       (inspection (inspect harness) (inspect thread) (inspect coder) (inspect coder-address) (inspect chat) (inspect goal))
       (work ~@(gfor q (+ work-forms list-reads) `(eval ~q)))
       (message-board (inspect board) (eval (read-since ~board 0)) (eval (read-since ~board 0 "search term"))
                      (eval (read-since ~board 0 (parent "1")))
                      (eval (read-since ~board 0 "search term" (parent "1")))
                      ~@(signal-forms 1 writable))
       (repository (eval (revisions)) (eval (changes)) (eval (changes draft)) (eval (changes coder-draft)) (eval (files))
                   (eval (source "programs.hy" 1 20)) (eval (source "programs.hy" 1 20 "HEAD"))
                   (eval (diff "coder.arti" 1 40 draft)))
       (evaluation (eval (run-clamp (min upper (max lower value)) 9 0 5))
                   (eval (+ 1 (* 2 3))) (eval (- 8 3)) (eval (min 1 2)) (eval (max 1 2)) (eval (list 1 2)))
       ~@(if (and writable (= os.name "posix"))
           [`(draft-actions (draft-open) (draft-edit (create "path.py" "text"))
                            (draft-edit (replace "path.py" "unique old text" "new text"))
                            ~@(if (= sys.platform "darwin") '((draft-check "test_module")) []))] [])
       (coding (code-status) ~@(if (and writable (= sys.platform "darwin"))
                                 `((code "goal") (code "goal" "git-branch-or-commit") ~interface) [])))))
