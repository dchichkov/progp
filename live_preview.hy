"""Compare pinned revisions offline and promote through the authorized route gate."""
(import hashlib json)
(import copy [deepcopy])
(import prog_eval [Need Suspension compile-prog read-prog start])
(import prog_library [root])
(import prog_store [Revision])

(defn _json [value] (json.dumps value :sort-keys True :allow-nan False))
(setv _trial-errors #(ValueError TypeError RuntimeError ArithmeticError LookupError AssertionError OSError StopIteration))

(defn _route [space environment candidate report]
  (when (not (isinstance candidate Revision)) (raise (ValueError "Expected a candidate revision handle.")))
  (setv call (get report "checkpoint") program (get call "name")
        trial (space.load candidate.id) active (space.active environment program))
  ;; Compare the stored metadata, not the handle's runner.
  (when (!= (cut candidate 0 -1) (cut trial 0 -1))
    (raise (ValueError "Candidate handle does not match the stored revision.")))
  (when (is active None) (raise (ValueError "No active revision for the requested program.")))
  (setv base (space.load active.id))
  (when (not (and (= trial.program base.program program) (= trial.params base.params)
                  (= (len base.params) (len (get call "args")))))
    (raise (ValueError "Candidate does not match the program and signature.")))
  (setv state (dfor [key value] (.items report) :if (not (in key #("candidates" "spent"))) key value))
  #(base trial {"kind" "live-preview/v1" "checkpoint_id" (get report "id") "environment" environment
                "checkpoint_digest" (.hexdigest (hashlib.sha256 (.encode (_json state) "utf-8")))
                "program" program "previous_revision_id" base.id "candidate_id" trial.id}))

(defn _run [space report rev simulate evaluate]
  (setv run (try
    (setv outcome (simulate (deepcopy report) rev))
    (json.loads (_json (dfor key ["result" "effects"] key (get outcome key))))
    (except [err _trial-errors] {"error" (or (str err) (. (type err) __name__))})))
  (setv pin (space.load rev.id)
        (get run "evaluation") (try
          (setv checks (json.loads (_json (evaluate pin))))
          (when (not (and (isinstance checks dict) (is (type (.get checks "passed")) bool)))
            (raise (ValueError "Evaluation must return evidence with a boolean passed field.")))
          checks
          (except [err _trial-errors] {"passed" False "error" (or (str err) (. (type err) __name__))})))
  run)

(defn preview [checkpoints call-id space environment candidate simulate evaluate]
  "Run both trials on separate checkpoint copies; the simulator owns its offline effect sink."
  (setv report (checkpoints.inspect call-id) [base trial evidence] (_route space environment candidate report)
        compare (compile-prog (read-prog (.read-text (/ root "preview.arti") :encoding "utf-8"))
                              {"trial" (fn [revision] (Need "trial" revision))})
        state (start compare base trial))
  ;; Yield before running a trial so its world owns a separate fuel and effect context.
  (while (isinstance state Suspension)
    (setv [rev] state.request.args
          state (.resume state (_run space report rev simulate evaluate))))
  (setv [(get evidence "previous") (get evidence "candidate")] state)
  (checkpoints.record call-id trial.id evidence)
  evidence)

(defn _recorded [report binding evidence]
  (when (isinstance evidence dict)
    (setv text (_json evidence))
    (for [entry (get report "candidates")]
      (setv saved (get entry "evidence"))
      (when (and (= (get entry "candidate_id") (get binding "candidate_id")) (isinstance saved dict)
                 (all (gfor [key value] (.items binding) (= (.get saved key) value))) (= (_json saved) text))
        (return saved)))))

(defn promote [checkpoints call-id space environment candidate preview-report [judge None]]
  "A supplied checked judge must return True on the stored previous and candidate outcomes."
  (setv report (checkpoints.inspect call-id) [base trial binding] (_route space environment candidate report)
        recorded (_recorded report binding preview-report))
  (when (is recorded None) (raise (ValueError "Preview evidence is missing, stale, or does not match.")))
  (setv run (.get recorded "candidate") checks (when (isinstance run dict) (.get run "evaluation")))
  (when (not (and (isinstance checks dict) (is (.get checks "passed") True)
                  (not (in "error" run)) (in "result" run) (in "effects" run)))
    (raise (ValueError "The candidate must pass both simulation and evaluation.")))
  (when (and (is-not judge None)
             (is-not (start judge (get recorded "previous") run) True))
    (raise (ValueError "The promotion judge did not approve the candidate.")))
  (space.activate environment trial base.id))
