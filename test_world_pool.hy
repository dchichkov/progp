(import unittest live_preview)
(import contextlib [closing])
(import checkpoint_world [PreviewRoutes finish-world no-developer restore-world skill-space world-space])
(import live_checkpoint [Checkpoints])
(import live_world [contracts environment evaluate-skill holdouts])
(import prog_checkpoint [freeze])
(import prog_eval [compile-prog read-prog start])
(import prog_library [data root])
(import prog_live [resolve-need])
(import releases [open-store])

(setv bodies ['(defprog offset [x] (max (min (+ x 3) 6) (min (+ (+ x x) -5) (+ x 3))))
              '(defprog offset [x] (+ 3 x))
              '(defprog offset [x] (min (max (+ x 3) 10) (max (min (+ (+ x x) 3) 10) (+ x 3))))])

(defclass WorldFixture [unittest.TestCase]
  (defn setUp [self]
    (setv self.db (open-store ":memory:"))
    (.addCleanup self self.db.close)
    (setv self.checks (Checkpoints self.db) self.skills (skill-space self.db True)
          self.effects [] app (.commit (world-space self.db self.effects) (read-prog (.read-text (/ root "live-world.arti"))))
          self.pending (resolve-need (start app.runner 5) self.skills environment no-developer)
          self.ident (.save self.checks app.id (freeze self.pending app.runner) self.effects (get contracts "offset" 0))
          self.routes (dfor name contracts name (.active self.skills environment name))
          self.base (get self.routes "offset")
          self.choices (lfor body bodies (.commit self.skills body self.base))
          self.grant 4 self.runs []))

  (defn simulate [self frozen revision]
    (when (>= (len self.runs) self.grant) (raise (ValueError "No remaining simulated futures.")))
    (.append self.runs revision.id)
    (setv [p effects] (restore-world self.db frozen))
    (finish-world p effects (PreviewRoutes self.routes revision)))

  (defn local-check [self rev] (evaluate-skill rev (get holdouts "offset"))))

(defclass FixturePreflight [WorldFixture]
  (defn test_paused_offset_and_old_pair_contract [self]
    (.assertEqual self self.pending.request.name "offset")
    (.assertEqual self self.effects [["tick!"] ["clamp" 5]])
    (for [c self.choices] (.assertTrue self (get (.local-check self c) "passed")))
    (setv proof (live_preview.preview self.checks self.ident self.skills environment
                   (get self.choices 0) self.simulate self.local-check))
    (.assertEqual self (get proof "candidate" "result") 6)
    (.assertEqual self self.runs [self.base.id (. (get self.choices 0) id)])))

(defclass PoolComparison [WorldFixture]
  (defn test_common_baseline_judges_three_futures_and_spends_the_original_once [self]
    (setv compare (getattr live_preview "preview_pool" None))
    (.assertTrue self (callable compare) "The public pool preview must share one pinned incumbent simulation.")
    (setv [low good high] self.choices
          proofs (compare self.checks self.ident self.skills environment [low good low high]
                          self.simulate self.local-check))
    (.assertEqual self self.runs [self.base.id low.id good.id high.id])
    (.assertEqual self (lfor p proofs (get p "candidate_id")) [low.id good.id high.id])
    (.assertEqual self (lfor p proofs (get p "candidate" "result")) [6 8 10])
    (.assertEqual self (lfor p proofs (get p "candidate" "evaluation" "passed")) [True True True])
    (.assertEqual self (lfor p proofs (get p "previous" "result")) [8 8 8])
    (.assertEqual self self.effects [["tick!"] ["clamp" 5]])
    (.assertEqual self (. self.skills (active environment "offset") id) self.base.id)
    (.assertFalse self (get (.inspect self.checks self.ident) "spent"))
    (setv choose (compile-prog '(defprog select [outcomes]
                                 (best outcomes (fn [p] (if (= (get (get p "candidate") "result") 8) 1 0)))) data)
          winner (choose proofs)
          judge (compile-prog '(defprog judge [old new] (= (get new "result") 8)) data))
    (.assertEqual self (get winner "candidate_id") good.id)
    (with [(.assertRaises self ValueError)]
      (live_preview.promote self.checks self.ident self.skills environment good
                            (| winner {"candidate_id" high.id}) judge))
    (live_preview.promote self.checks self.ident self.skills environment good winner judge)
    (with [(.assertRaises self ValueError)]
      (live_preview.promote self.checks self.ident self.skills environment low (get proofs 0) judge))
    (.claim self.checks self.ident)
    (.assertEqual self (get (finish-world self.pending self.effects self.skills) "result") 8)
    (.assertEqual self self.effects [["tick!"] ["clamp" 5] ["offset" 8] ["reuse" 8]])
    (with [(.assertRaises self ValueError)] (.claim self.checks self.ident))))
