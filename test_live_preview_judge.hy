"""Promotion can use a checked program to compare recorded trial outcomes."""
(import inspect unittest)
(import contextlib [closing])
(import pathlib [Path])
(import tempfile [TemporaryDirectory])

(import checkpoint_world [PreviewRoutes finish-world restore-world skill-space world-space])
(import live_checkpoint [Checkpoints])
(import live_preview [preview promote])
(import live_world [contracts environment evaluate-skill holdouts])
(import prog_checkpoint [freeze])
(import prog_eval [Suspension compile-prog read-prog start])
(import prog_library [data])
(import releases [open-store])

(defn checked-judge [body]
  (compile-prog (read-prog (+ "(defprog judge [previous candidate] " body ")")) data))

(defclass LivePreviewJudgeTests [unittest.TestCase]
  (defn test_checked_judge_distinguishes_passing_trials [self]
    (.assertIn self "judge" (. (inspect.signature promote) parameters))
    (with [folder (TemporaryDirectory)
           db (closing (open-store (str (/ (Path folder) "world.sqlite3"))))]
      (setv skills (skill-space db True)
            journal (Checkpoints db)
            effects []
            routes (dfor name contracts name (.active skills environment name))
            base (get routes "offset")
            world (world-space db effects)
            app (.commit world (read-prog
              "(defprog live-world [reading] (need \"clamp\" (mark! \"offset\" (need \"offset\" reading))))"))
            pending (start app.runner 1000003))
      (.assertIsInstance self pending Suspension)
      (.assertEqual self pending.request.name "offset")
      (setv ident (.save journal app.id (freeze pending app.runner) effects (get contracts "offset" 0)))

      (defn simulate [saved rev]
        (setv [resumed trace] (restore-world db saved))
        (finish-world resumed trace (PreviewRoutes routes rev)))

      (defn record [source]
        (setv rev (.commit skills (read-prog source) base)
              receipt (preview journal ident skills environment rev simulate
                        (fn [pin] (evaluate-skill pin (get holdouts pin.program))))
              saved (next (gfor entry (get (.inspect journal ident) "candidates")
                                :if (= (get entry "candidate_id") rev.id)
                                (get entry "evidence")) None))
        (.assertIsInstance self saved dict)
        (.assertEqual self receipt saved)
        #(rev saved))

      (setv [steady steady-report] (record "(defprog offset [x] (+ (+ x 2) 1))")
            [shifted shifted-report] (record "(defprog offset [x] (+ (+ x 3) (min 1 (max 0 (+ x -1000002)))))")
            judge (checked-judge "(if (= (get (get previous \"evaluation\") \"passed\") (get (get candidate \"evaluation\") \"passed\")) (if (= (get previous \"result\") (get candidate \"result\")) (= (get previous \"effects\") (get candidate \"effects\")) (= 0 1)) (= 0 1))"))
      (for [[report expected-trace verdict] [[steady-report [["offset" 1000006]] True]
                                           [shifted-report [["offset" 1000007]] False]]]
        (setv previous (get report "previous") candidate (get report "candidate"))
        (.assertIs self (get previous "evaluation" "passed") True)
        (.assertIs self (get candidate "evaluation" "passed") True)
        (.assertEqual self (get previous "result") 10)
        (.assertEqual self (get candidate "result") 10)
        (.assertEqual self (get previous "effects") [["offset" 1000006]])
        (.assertEqual self (get candidate "effects") expected-trace)
        (.assertIs self (start judge previous candidate) verdict))

      (defn assert-rejected [rev receipt policy]
        ;; A refusal may raise, but must not change the active route.
        (try (promote journal ident skills environment rev receipt :judge policy)
             (except [Exception] None))
        (.assertEqual self (. (.active skills environment "offset") id) base.id))

      (assert-rejected shifted shifted-report judge)
      (assert-rejected steady steady-report (checked-judge "1"))
      (assert-rejected steady steady-report (checked-judge "(get candidate \"missing-field\")"))
      (setv [bad bad-report] (record "(defprog offset [x] (+ x 4))"))
      (.assertIs self (get bad-report "candidate" "evaluation" "passed") False)
      (assert-rejected bad bad-report (checked-judge "(= 1 1)"))

      (try (promote journal ident skills environment steady steady-report :judge judge)
           (except [err Exception]
             (.fail self (+ "The approving judge did not admit the candidate: " (repr err)))))
      (.assertEqual self (. (.active skills environment "offset") id) steady.id))))
