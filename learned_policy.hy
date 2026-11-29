"""Offline policy distillation on an integer line; no model or hardware required."""
(import argparse json operator)
(import contextlib [closing])
(import itertools [product])
(import pathlib [Path])
(import tempfile [TemporaryDirectory])
(import prog_eval [read-prog])
(import prog_library [library])
(import prog_store [Space])
(import releases [open-store])

(setv train [[-5 -2] [5 2] [0 0] [8 7] [-8 -7]]
      confirm [[11 14] [-12 -15] [16 16]]
      gate [[21 26] [29 27] [-20 -20]]
      test [[-30 -24] [35 31] [40 40]])

(defn evaluate [policy cases probes]
  (setv before (get probes 0) rows [])
  (for [[start target] cases]
    (setv pos start steps 0)
    (while (and (!= pos target) (< steps 12))
      (+= pos (policy pos target))
      (+= steps 1))
    (setv terminal (when (= pos target) (policy pos target)))
    (.append rows {"start" start "target" target "final" pos "steps" steps
                   "terminal_action" terminal "success" (= terminal 0)}))
  {"episodes" rows "successes" (sum (gfor row rows (get row "success")))
   "steps" (sum (gfor row rows (get row "steps"))) "lookahead_probes" (- (get probes 0) before)})

(defn rank [stats]
  ;; Prefer success, then fewer steps, then less simulated planning work.
  #((get stats "successes") (- (get stats "steps")) (- (get stats "lookahead_probes"))))

(defn run []
  "Return JSON-ready evidence from a fresh route, including evaluation after reopen."
  (setv probes [0] confirmation {} activation {})
  (defn teacher [start target]
    (defn loss [moves]
      (setv pos start total 0)
      (for [move moves]
        (+= (get probes 0) 1)
        (+= pos move)
        (+= total (abs (- pos target))))
      total)
    (get (min (product [-1 0 1] :repeat 3) :key loss) 0))
  (setv caps {"+" operator.add "-" operator.sub "*" operator.mul "<" operator.lt
              "lookahead" teacher}
        observations (lfor [p t] train [p t (teacher p t)]))
  (with [tmp (TemporaryDirectory)]
    (setv path (str (/ (Path tmp) "policy.sqlite")))
    (with [db (closing (open-store path))]
      (setv space (Space db caps)
            incumbent (.commit space "(defprog policy [pos target] (lookahead pos target))")
            pool (lfor w (range -2 3) b (range -2 3)
                   (.commit space (read-prog f"(defprog policy [pos target]
                     (let [z (+ (* {w} (- target pos)) {b})]
                       (if (< z 0) -1 (if (< 0 z) 1 0))))") incumbent)))
      (defn train-score [rev]
        (sum (gfor [p t label] observations (= (rev p t) label))))
      (defn confirm-score [rev]
        (setv stats (evaluate rev confirm probes) (get confirmation rev.id) stats)
        (if (= rev.id incumbent.id) 0
          (if (> (rank stats) (rank (get confirmation incumbent.id))) 1 -1)))
      (setv [proposed trials fresh] ((library "discover") incumbent pool train-score confirm-score)
            learned (get (get fresh 1) "value")
            mistakes (- (len observations) (max (gfor row trials (get row "result")))))
      (defn gate-check [rev]
        (setv stats (evaluate rev gate probes) (get activation rev.id) stats)
        (if (= rev.id incumbent.id)
          (= (get stats "successes") (len gate))
          (> (rank stats) (rank (get activation incumbent.id)))))
      (.authorize space "line" "policy" "line-heldout-v1" gate-check)
      (setv retained-id (.activate space "line" incumbent None))
      ;; Preflight a rejection without swallowing SQLite or route errors.
      (when (and (!= proposed.id retained-id) (gate-check proposed))
        (setv retained-id (.activate space "line" proposed retained-id))))
    (with [db (closing (open-store path))]
      (setv retained (.active (Space db caps) "line" "policy"))
      (when (or (is retained None) (!= retained.id retained-id))
        (raise (RuntimeError "Reopened route did not retain the selected revision.")))
      {"training" {"observations" observations "hypotheses" (len trials) "disagreements" mistakes}
       "revisions" {"incumbent" incumbent.id "learned" learned.id "confirmed" proposed.id
                    "retained" retained.id}
       "learned_source" learned.source "retained_source" retained.source
       "confirmation" confirmation "activation" activation
       "evaluation" (evaluate retained test probes)})))

(when (= __name__ "__main__")
  (setv parser (argparse.ArgumentParser :description __doc__))
  (.add-argument parser "--out" :type Path :required True)
  (setv args (.parse-args parser))
  (.write-text args.out (+ (json.dumps (run) :indent 2) "\n") :encoding "utf-8"))
