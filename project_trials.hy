"Compare the deployed project strategies on two held-out Git repairs."
(import argparse json os sqlite3 time)
(import contextlib [closing])
(import pathlib [Path])
(import tempfile [TemporaryDirectory])
(import git_publish [git])
(import harness_evolution [strategy-ops])
(import inference [CallBudget])
(import prog_store [Space])
(import project_agent [digest experiment policy save-report strategy-route])
(import project_ci [check-project run-holdout-case])
(import project_fixture [replay])
(import releases [version])

(setv roles ["incumbent" "winner"] max-requests 8
      witness-actor "witness-trials@progp.test")

(defn tasks []
  [{"name" "event-dedup" "file" "events.hy"
    "goal" "Repair unique-events(ids): given a list of integer event IDs, return a fresh list containing each distinct ID once, in first-occurrence order. Do not modify ids. Empty input returns a fresh empty list."
    "before" "(defn unique-events [ids] (list ids))"
    "after" "(defn unique-events [ids] (list (dict.fromkeys ids)))"
    "public" "import unittest
from events import unique_events

class Public(unittest.TestCase):
    def test_distinct(self):
        ids = [7, 1, 4]
        actual = unique_events(ids)
        self.assertEqual(actual, [7, 1, 4])
        self.assertEqual(ids, [7, 1, 4])
        self.assertIsNot(actual, ids)
"
    "acceptance" "(import unittest events [unique-events])
(defclass Dedup [unittest.TestCase]
  (defn test-order [self]
    (setv ids [4 2 4 3 2] result (unique-events ids))
    (.assertEqual self result [4 2 3])
    (.assertEqual self ids [4 2 4 3 2])
    (.assertIsNot self result ids)))"
    "hidden" "import unittest
from itertools import product
from events import unique_events

class HeldOut(unittest.TestCase):
    def test_first_occurrence(self):
        for size in range(6):
            for values in product((-7, 0, 19), repeat=size):
                ids = list(values)
                with self.subTest(ids=values):
                    self.assertEqual(unique_events(ids),
                        [x for i, x in enumerate(values) if values.index(x) == i])
                    self.assertEqual(ids, list(values))

    def test_fresh_on_every_call(self):
        for ids in ([], [-8], [-8, 5, -8]):
            original = ids[:]
            first = unique_events(ids)
            second = unique_events(ids)
            self.assertIsNot(first, ids)
            self.assertIsNot(first, second)
            first.append(999)
            self.assertEqual(ids, original)
            self.assertNotIn(999, second)
"}
   {"name" "interval-coalescing" "file" "windows.hy"
    "goal" "Repair coalesce(intervals): given a list of (start, end) integer tuples with start < end, return a fresh list of half-open interval tuples sorted by start. Merge strictly overlapping intervals, including overlap chains, but do not merge intervals that only touch at an endpoint. Do not modify the input. Empty input returns a fresh empty list."
    "before" "(defn coalesce [intervals] (sorted intervals))"
    "after" "(defn coalesce [intervals]
  (setv merged [])
  (for [[start end] (sorted intervals)]
    (if (and merged (< start (get merged -1 1)))
      (setv (get merged -1) #((get merged -1 0) (max end (get merged -1 1))))
      (.append merged #(start end))))
  merged)"
    "public" "import unittest
from windows import coalesce

class Public(unittest.TestCase):
    def test_touching(self):
        spans = [(4, 6), (2, 4)]
        self.assertEqual(coalesce(spans), [(2, 4), (4, 6)])
        self.assertEqual(spans, [(4, 6), (2, 4)])
"
    "acceptance" "(import unittest windows [coalesce])
(defclass Coalescing [unittest.TestCase]
  (defn test-overlap [self]
    (setv spans [#(6 7) #(3 6) #(1 4)])
    (.assertEqual self (coalesce spans) [#(1 6) #(6 7)])
    (.assertEqual self spans [#(6 7) #(3 6) #(1 4)])))"
    "hidden" "import unittest
from itertools import product
from windows import coalesce

def components(values):
    pending = set(values)
    groups = []
    while pending:
        lo, hi = pending.pop()
        while True:
            overlap = {(a, b) for a, b in pending if max(a, lo) < min(b, hi)}
            if not overlap:
                break
            pending -= overlap
            lo = min(lo, min(a for a, _ in overlap))
            hi = max(hi, max(b for _, b in overlap))
        groups.append((lo, hi))
    return sorted(groups)

class HeldOut(unittest.TestCase):
    def test_components(self):
        pool = ((-9, -4), (-4, 0), (-7, -2), (-6, -5), (0, 5), (2, 8))
        for size in range(5):
            for values in product(pool, repeat=size):
                spans = list(values)
                with self.subTest(spans=values):
                    actual = coalesce(spans)
                    self.assertEqual(actual, components(values))
                    self.assertEqual(spans, list(values))
                    self.assertIsNot(actual, spans)

    def test_bridge_and_touch(self):
        self.assertEqual(coalesce([(2, 4), (4, 5), (-2, 0), (-1, 3), (2, 4)]),
                         [(-2, 4), (4, 5)])
"}])

(defn read-strategies [store]
  (setv origin (/ store.parent "report.json") declared (json.loads (.read-text origin))
        ids (lfor role roles (get declared role)) pins {} info {})
  (when (not (and (all (gfor ident ids (and (isinstance ident str) ident)))
                  (!= (get ids 0) (get ids 1))))
    (raise (ValueError "Expected distinct incumbent and winner revision IDs in the sibling report.")))
  (with [db (closing (sqlite3.connect (+ (.as-uri store) "?mode=ro") :uri True))]
    (when (!= (version db "project" "develop") (get ids 1))
      (raise (ValueError "The sibling report's winner is not the active project/develop revision.")))
    (setv space (Space db (dict.fromkeys strategy-ops (fn [#* _] None))))
    (for [[role ident] (zip roles ids)]
      (setv pin (.load space ident)
            query (.execute db "SELECT d.* FROM deployments AS d JOIN checks AS c
              ON c.revision=d.revision AND c.suite=d.suite AND c.passed=1
              WHERE d.environment='project' AND d.program='develop'
                AND d.revision=? AND d.action='deploy' ORDER BY d.rowid DESC LIMIT 1" [ident])
            deployed (.fetchone query))
      (when (not (and (= pin.id ident) (= pin.program "develop") (= pin.params #("files")) deployed))
        (raise (ValueError f"{role} is not a checked deployment of develop [files].")))
      (setv (get pins role) pin
            (get info role) {"id" pin.id "source" pin.source "sha256" (digest pin.source)
                             "prior_deployment" (dfor [column value] (zip query.description deployed)
                                                  (get column 0) value)})))
  #(pins info))

(defn seed [repo task]
  (.mkdir repo)
  (git repo "init" "-q" "-b" "main")
  (.write-text (/ repo "README.md") (+ (get task "goal") "\n") :encoding "utf-8")
  (.write-text (/ repo "GUIDELINES.md") "Review the change against the public contract and tests.\n")
  (.write-text (/ repo (get task "file")) (+ (get task "before") "\n"))
  (.write-text (/ repo "test_public.py") (get task "public"))
  (git repo "add" "--" "README.md" "GUIDELINES.md" "test_public.py" (get task "file"))
  (setv date "2000-01-01T00:00:00+00:00")
  (git repo "-c" "user.name=Benchmark" "-c" "user.email=fixture@progp.test"
       "-c" "commit.gpgsign=false" "commit" "-qm" "Seed repair task"
       :env (| (dict os.environ) {"GIT_AUTHOR_DATE" date "GIT_COMMITTER_DATE" date}))
  (git repo "rev-parse" "HEAD"))

(defn fixture-model [task]
  (setv filename (get task "file") goal (get task "goal"))
  (replay `(milestone ~goal [~filename] "Review the edge cases.")
          `(acceptance "test_feature.hy" ~(get task "acceptance"))
          `(edits (replace ~filename ~(get task "before") ~(get task "after")))
          '(review "The repair preserves the caller's input and asserts the missing behavior." 8)))

(defn publish [out repo base task role pin repeat provider-factory [witness-from None] * [row-budget None]]
  (setv begin (time.monotonic) allowance (CallBudget max-requests)
        witness (= pin.program "witness")
        branch (if (and witness (is repeat None)) role f"{role}-{repeat}")
        folder (/ out f"{(get task "name")}-{branch}")
        backend (if provider-factory "subscription" "fixture")
        actor (if witness witness-actor "trials@progp.test")
        row {"task" (get task "name") "role" role "revision" pin.id "repeat" repeat
             "base" base "branch" branch "status" "repair-failed" "max_requests" max-requests
             "serial_requests" 0 "run_report" (str (/ folder "report.json"))})
  (when witness
    (.update row {"backend" backend "actor" actor "sha256" (digest pin.source)
                  "prior_report" (when witness-from (str witness-from))}))
  (defn run-publication []
    (setv delegate (if provider-factory (provider-factory) (fixture-model task)))
    (defn invoke [request-policy prompt]
      (.reserve allowance)
      (setv call (+ 1 (get row "serial_requests")) (get row "serial_requests") call
            reply (delegate request-policy prompt))
      ;; Do not infer a bill from token counts or count fixture tokens as real usage.
      (when provider-factory
        (setv measured (dfor key ["usage" "actual_usd" "billed_usd"]
                         :if (is-not (.get reply key) None) key (get reply key)))
        (when measured
          (.append (.setdefault row "provider_receipts" []) (| {"call" call} measured))))
      reply)
    (setv options (if witness {"witness_from" witness-from "witness_route" (fn [] pin)} {})
          token (when (not witness) (.set strategy-route (fn [] pin))))
    (try
      (setv report (experiment repo base None (get task "goal") invoke folder
                     :branch branch :backend backend :actor actor #** options))
      (finally (when (not witness) (.reset strategy-route token))))
    (setv (get row "stages") (lfor receipt (get report "requests") (get receipt "stage"))
          policy-key (if witness "witness_policy" "strategy")
          commit (.get report "commit"))
    (when witness
      (setv (get row "witness_policy") (.get report policy-key))
      (when (in "witness" report)
        (setv (get row "experiment_witness") (get report "witness"))))
    (cond
      (!= (get report "status") "passed")
        (setv (get row "error") (.get report "error" "Project experiment failed."))
      (not (and (= (get report "base") base)
                (= (get report policy-key "revision") pin.id)
                (= (get report policy-key "sha256") (digest pin.source)) commit
                (or (not witness)
                    (and (= (.get report "branch" branch) branch)
                         (= (git repo "rev-parse" (+ "refs/heads/" branch)) commit)))))
        (setv (get row "error")
          (if witness "Publication did not match the pinned witness policy, base, and branch commit."
                      "Publication did not match the pinned base and strategy."))
      True (setv (get row "status") "published" (get row "commit") commit)))
  (try
    (if (is row-budget None)
      (run-publication)
      (do
        (import run_budget :as budget)
        (setv [tokens seconds] row-budget)
        (with [_scope (if (is (.get budget.active) None)
                        (budget.run-budget tokens seconds)
                        (budget.allocate tokens :seconds seconds))]
          (budget.time-limit)
          (run-publication))))
    (except [error Exception] (setv (get row "error") f"{(. (type error) __name__)}: {error}")))
  (setv (get row "public_seconds") (- (time.monotonic) begin)
        (get row "seconds") (get row "public_seconds"))
  row)

(defn receipt-total [row]
  "Return a trial total only when every provider call has a billing receipt."
  (import math)
  (setv calls (get row "serial_requests") receipts (.get row "provider_receipts" []))
  (when (and (> calls 0) (= calls (len receipts)))
    (setv total 0)
    (for [[call receipt] (enumerate receipts 1)]
      (setv amount (.get receipt "actual_usd" (.get receipt "billed_usd")))
      (when (not (and (= (.get receipt "call") call) (in (type amount) [int float])
                      (math.isfinite amount) (>= amount 0)))
        (return None))
      (+= total amount))
    total))

(defn _stored-holdout-verdict [row]
  "Read a stored verdict and the observation time of a verified pass."
  (setv status (.get row "status") h (.get row "holdout")
        outcome "unverified" observed None)
  (when (not (isinstance status str))
    (raise (ValueError "Missing or invalid trial verification status.")))
  (when (and (is-not h None) (not (isinstance h dict)))
    (raise (ValueError "Invalid trial holdout: expected a record or null.")))
  ;; A verifier error can leave a partial record without a completed verdict.
  (when (in status ["passed" "holdout-failed"])
    (if (or (in "holdout_seconds" row)
            (and h (any (gfor key ["suite_sha256" "executed_case_ids" "passed_count"] (in key h)))))
      (do
        (when (is h None) (raise (ValueError "Missing external holdout record.")))
        (setv commit (.get h "commit") sha (.get h "suite_sha256")
              ids (.get h "executed_case_ids") passed (.get h "passed_count"))
        (when (not (and (isinstance commit str) commit (= commit (.get row "commit"))
                        (isinstance sha str) sha
                        (isinstance ids list) ids
                        (all (gfor ident ids (and (isinstance ident str) ident)))
                        (= (len ids) (len (set ids)))
                        (is (type passed) int) (<= 0 passed (len ids))))
          (raise (ValueError "Invalid external holdout commit, suite digest, case IDs, or passed count.")))
        (setv outcome (if (= passed (len ids)) "passed" "failed"))
        (when (!= status (if (= outcome "passed") "passed" "holdout-failed"))
          (raise (ValueError "External holdout verdict disagrees with the passed count."))))
      (when (and h (= (.get h "tests") 2))
        (setv outcome (cond (and (= status "passed") (is (.get h "passed") True)) "passed"
                            (and (= status "holdout-failed") (is (.get h "passed") False)) "failed"
                            True "unverified")))))
  (when (and (= status "passed") (!= outcome "passed"))
    (raise (ValueError (.format "Trial {} ({}, repeat {}) claims a pass without matching holdout evidence."
                               (.get row "task") (.get row "role") (.get row "repeat")))))
  (when (= outcome "passed")
    (setv observed (.get row "valid_observed_at_seconds"))
    (when (not (and (in (type observed) [int float]) (<= 0 observed) (< observed (float "inf"))))
      (raise (ValueError "Verified pass requires a finite, nonnegative observation time."))))
  #(outcome observed))

(defn study-summary [report]
  (when (not (isinstance report dict))
    (raise (ValueError "Expected a study report.")))
  ;; The producer adds these fields only after the verification loop.
  (setv seconds (.get report "seconds"))
  (when (not (and (isinstance (.get report "ranking") #(list dict))
                  (isinstance (.get report "transfer") dict)
                  (in (type seconds) [int float]) (<= 0 seconds) (< seconds (float "inf"))))
    (raise (ValueError "Study report is not final.")))
  (setv task-list (.get report "tasks") strategies (.get report "strategies")
        repeats (.get report "repeats") rows (.get report "trials"))
  ;; The expected row count plus valid, distinct cells proves full coverage.
  (when (not (and (isinstance task-list list) task-list
                  (isinstance strategies dict) (= (set strategies) (set roles))
                  (is (type repeats) int) (> repeats 0)
                  (isinstance rows list) (= (len rows) (* (len task-list) (len roles) repeats))))
    (raise (ValueError "Invalid study trial grid.")))
  (setv families {} groups {} seen (set))
  (for [task task-list]
    (when (not (isinstance task dict)) (raise (ValueError "Invalid study task.")))
    (setv name (.get task "name") family (.get task "family"))
    (when (not (and (isinstance name str) name (not-in name families) (isinstance family str)))
      (raise (ValueError "Invalid or duplicate study task.")))
    (setv (get families name) family))
  (for [row rows]
    (when (not (isinstance row dict)) (raise (ValueError "Invalid study trial row.")))
    (setv task (.get row "task") role (.get row "role") repeat (.get row "repeat"))
    (when (not (and (isinstance task str) (in task families)
                    (isinstance role str) (in role roles)
                    (is (type repeat) int) (<= 1 repeat repeats)))
      (raise (ValueError "Invalid study trial cell.")))
    (setv cell #(task role repeat))
    (when (in cell seen) (raise (ValueError "Duplicate study trial cell.")))
    (.add seen cell)
    (setv strategy (get strategies role)
          pin (when (isinstance strategy dict) (.get strategy "id")))
    (when (not (and (isinstance pin str) pin (= pin (.get row "revision"))))
      (raise (ValueError "Trial does not match its pinned revision.")))
    (setv family (get families task) host (.get row "host_commit"))
    (when (and (is-not host None) (not (and (isinstance host str) host)))
      (raise (ValueError "Invalid trial host commit.")))
    (setv key (if (is host None) #(family pin) #(family pin host))
          counts (.setdefault groups key {"passed" 0 "failed" 0 "unverified" 0 "cost" 0})
          [outcome _] (_stored-holdout-verdict row)
          cost (receipt-total row))
    (+= (get counts outcome) 1)
    (when (is-not (get counts "cost") None)
      (setv (get counts "cost") (when (is-not cost None) (+ (get counts "cost") cost)))))
  (setv entries [])
  (for [[key counts] (sorted (.items groups))]
    (setv cost (get counts "cost"))
    (.append entries `(group ~@key (passed ~(get counts "passed")) (failed ~(get counts "failed"))
                             (unverified ~(get counts "unverified")) (actual-usd ~(if (is cost None) 'unknown cost)))))
  `(study-review ~@entries))

(defn publish-review [report-path board actor topic grant * [run-ref None]]
  "Publish a completed study summary, optionally replying to an operator-selected public finding."
  (when (and (is-not run-ref None) (not (and (isinstance run-ref str) run-ref)))
    (raise (ValueError "Expected an opaque public finding reference.")))
  (import hashlib)
  (import agent_forms [source-of])
  (import mail_store [member? send!])
  (import prog_library [library])
  (setv path (.resolve (Path report-path)) route (source-of topic))
  (defn authorize []
    (when (not (and (isinstance topic hy.models.Expression) (= grant #((str path) actor route))
                    (= path (.resolve (Path report-path))) (member? board actor route)))
      (raise (PermissionError "Study review requires a matching grant and topic membership."))))
  (authorize)
  (setv summary (study-summary (json.loads (.read-text path :encoding "utf-8")))
        event (+ "study-review:" (.hexdigest (hashlib.sha256 (.encode (json.dumps grant))))))
  (defn selected-finding []
    (authorize)
    (when (is-not run-ref None)
      (for [[ident text] (.execute board "SELECT id,body FROM messages
          WHERE destination=? AND body GLOB '(usage-finding *' AND instr(body, ?) > 0
          ORDER BY id" [route run-ref])]
        (setv form (hy.read text))
        (when (and (isinstance form hy.models.Expression) (= (len form) 4)
                   (= (list (cut form 0 2)) (list '(usage-finding reproduce-error)))
                   (isinstance (get form 2) hy.models.Integer) (<= 2 (get form 2))
                   (isinstance (get form 3) hy.models.String) (= (str (get form 3)) run-ref))
          (return #(ident form))))))
  (defn visible-run-finding []
    (setv selected (selected-finding))
    (when (is-not selected None) (get selected 1)))
  (defn post [body [finding None]]
    (with [board]
      (authorize)
      (when (!= body summary) (raise (ValueError "Expected the granted study summary.")))
      (setv payload summary parent None)
      (when (is-not finding None)
        (setv selected (selected-finding))
        (when (or (is selected None) (!= (hy.as-model finding) (get selected 1)))
          (raise (PermissionError "Expected the current run's visible finding.")))
        (setv [parent visible] selected
              payload (hy.models.Expression (+ (list summary) [visible]))))
      (send! board event actor topic payload parent)))
  ((library "study-review" {"read-study-summary" (fn [] summary)
                            "read-visible-run-finding" visible-run-finding
                            "post-study-summary!" (fn [body] (post body))
                            "post-study-summary-with-finding!" (fn [body finding] (post body finding))})))

(defn _verify-external-holdout [repo row pin]
  (setv commit (get pin "commit") suite (get pin "suite")
        sha (get pin "suite_sha256") ids (get pin "case_ids"))
  (when (or (!= commit (get row "commit")) (!= sha (digest suite))
            (!= commit (git repo "rev-parse" "--verify" (+ "refs/heads/" (get row "branch")))))
    (raise (ValueError "The holdout pin does not match the published commit or suite digest.")))
  (setv manifest (json.loads suite)
        module (get manifest "module") function (get manifest "function")
        cases (get manifest "cases") by-id {})
  (when (or (not (isinstance module str))
            (not (all (gfor part (.split module ".") (.isidentifier part))))
            (not (isinstance function str)) (not (.isidentifier function))
            (not (isinstance cases list)) (not (isinstance ids list)) (not ids))
    (raise (ValueError "Invalid holdout suite or case list.")))
  (for [case cases]
    (setv ident (get case "id"))
    (when (or (not (isinstance ident str)) (not ident) (in ident by-id)
              (not (isinstance (get case "args") list)) (not (in "expected" case)))
      (raise (ValueError "Invalid or duplicate holdout case.")))
    (setv (get by-id ident) case))
  (when (or (!= (len ids) (len by-id)) (!= (set ids) (set by-id)))
    (raise (ValueError "The suite does not contain exactly the pinned holdout cases.")))
  (with [folder (TemporaryDirectory)]
    (setv checkout (/ (Path folder) "checkout"))
    (git repo "clone" "--quiet" "--no-local" "--no-checkout" "--"
         (str (.resolve (Path repo))) (str checkout))
    (git checkout "checkout" "--quiet" "--detach" commit)
    (when (!= (git checkout "rev-parse" "HEAD") commit)
      (raise (ValueError "The holdout checkout does not match the pinned commit.")))
    (setv executed [] report {"commit" commit "suite_sha256" sha
                             "executed_case_ids" executed "passed_count" 0}
          (get row "holdout") report)
    ;; Only call arguments cross the sandbox boundary; the driver owns the assertions and verdict.
    (for [ident ids]
      (setv case (get by-id ident)
            actual (run-holdout-case checkout module function (get case "args")))
      (.append executed ident)
      (when (= actual (get case "expected"))
        (+= (get report "passed_count") 1)))
    (setv (get row "status")
          (if (= (get report "passed_count") (len ids)) "passed" "holdout-failed"))))

(defn verify [repo task row started [external-holdout None]]
  (when (!= (get row "status") "published") (return))
  (when (is-not external-holdout None)
    (setv begin (time.monotonic))
    (try
      (_verify-external-holdout repo row external-holdout)
      (except [error Exception]
        (setv (get row "status") "evaluation-error"
              (get row "error") f"{(. (type error) __name__)}: {error}"))
      (finally
        (setv (get row "holdout_seconds") (- (time.monotonic) begin)
              (get row "seconds") (- (time.monotonic) started))))
    (when (= (get row "status") "passed")
      (setv (get row "valid_observed_at_seconds") (get row "seconds")))
    (return))
  (setv begin (time.monotonic) (get row "status") "holdout-failed")
  (try
    (with [tmp (TemporaryDirectory)]
      (setv checkout (/ (Path tmp) "candidate"))
      (git repo "clone" "--quiet" "--no-local" "--single-branch" "--branch"
           (get row "branch") (str repo) (str checkout))
      (when (!= (git checkout "rev-parse" "HEAD") (get row "commit"))
        (raise (ValueError "Verification checkout does not match the published commit.")))
      (with [stream (.open (/ checkout "test_trial_holdout.py") "x" :encoding "utf-8")]
        (.write stream (get task "hidden")))
      (setv result (check-project checkout ["test_trial_holdout"])
            (get row "holdout") result)
      (if (and (get result "passed") (= (get result "tests") 2))
        (setv (get row "status") "passed")
        (setv (get row "error") "The independent suite did not pass both tests.")))
    (except [error Exception] (setv (get row "error") f"{(. (type error) __name__)}: {error}")))
  (setv (get row "verification_seconds") (- (time.monotonic) begin)
        (get row "seconds") (+ (get row "public_seconds") (get row "verification_seconds")))
  (when (= (get row "status") "passed")
    (setv (get row "first_valid_seconds") (get row "seconds")
          (get row "valid_observed_at_seconds") (- (time.monotonic) started))))

(defn trial-summaries [rows task-list read-verdict]
  "Aggregate counts and timing; the caller supplies the evidence reader."
  (setv summaries {})
  (for [role roles]
    (setv runs (lfor row rows :if (= (get row "role") role) row)
          verified (lfor row runs #((read-verdict row) row))
          passed (lfor [[outcome _] row] verified :if (= outcome "passed") row)
          (get summaries role)
            {"runs" (len runs) "independent_passes" (len passed)
             "passes_by_task" (dfor task task-list (get task "name")
                                (sum (gfor row passed (= (get row "task") (get task "name")))))
             "serial_requests" (sum (gfor row runs (get row "serial_requests")))
             "passing_serial_requests" (sum (gfor row passed (get row "serial_requests")))
             "first_valid_observed_at_seconds" (min (gfor [[outcome observed] _] verified :if (= outcome "passed") observed) :default None)}))
  summaries)

(defn rank [rows task-list]
  (setv summaries (trial-summaries rows task-list _stored-holdout-verdict))
  (defn score [role]
    #((get summaries role "independent_passes") (- (get summaries role "passing_serial_requests"))))
  (setv best (max (map score roles)) leaders (lfor role roles :if (= (score role) best) role))
  (for [role roles] (setv (get summaries role "rank") (if (in role leaders) 1 2)))
  {"rule" "More independent passes, then fewer serial requests over passing runs; otherwise tied. Timing is descriptive."
   "tie" (= (len leaders) 2) "leaders" leaders "strategies" summaries})

(defn paired-results [pairs left right]
  (setv joint (lfor pair pairs
                    :if (and (= (get pair left "status") "passed")
                             (= (get pair right "status") "passed"))
                    pair))
  (defn summarize [role]
    {"independent_failures" (sum (gfor pair pairs (!= (get pair role "status") "passed")))
     "paired_serial_requests" (sum (gfor pair joint (get pair role "serial_requests")))})
  #((summarize left) (summarize right) (len joint)))

(defn transfer [rows task-list pins]
  "Calibrate on other families and evaluate the pinned nominee on the excluded family."
  (setv families (dfor task task-list (get task "name") (get task "family"))
        by-family (dfor family (.values families) family {})
        folds {})
  (for [row rows]
    (setv name (get row "task")
          pair (.setdefault (get by-family (get families name)) #(name (get row "repeat")) {}))
    (setv (get pair (get row "role")) row))
  (defn score [summary]
    #((get summary "independent_failures") (get summary "paired_serial_requests")))
  (defn outcome [candidate baseline]
    (setv a (score candidate) b (score baseline))
    (cond (< a b) "win" (> a b) "loss" True "tie"))
  (for [[family pairs] (.items by-family)]
    (setv calibration-families (lfor other by-family :if (!= other family) other)
          calibration-pairs (lfor other calibration-families pair (.values (get by-family other)) pair)
          [winner baseline calibration-joint] (paired-results calibration-pairs "winner" "incumbent")
          calibration-outcome (outcome winner baseline)
          nominee (if (= calibration-outcome "win") "winner" "incumbent")
          [candidate control joint] (paired-results (.values pairs) nominee "incumbent")
          (get folds family)
            {"calibration_families" calibration-families
             "calibration" {"winner" winner "incumbent" baseline
                            "joint_passes" calibration-joint "outcome" calibration-outcome}
             "nominee" nominee "nominee_revision" (. (get pins nominee) id)
             "held_out" {"nominee" candidate "incumbent" control}
             "joint_passes" joint "outcome" (outcome candidate control)}))
  {"rule" "Count any run without an independent pass as a failure. Prefer fewer failures, then fewer serial requests on jointly passing task/repeat pairs. Keep the incumbent on a calibration tie; if nominated, it is compared with itself on the held-out family."
   "folds" folds})

(defn study [store out repeats provider-factory * [row-budget None] [external-holdouts None]]
  "Run a paired study, optionally limiting each publication to #(tokens seconds).
  External holdout pins replace built-in suites only for the named tasks."
  (setv [pins sources] (read-strategies store) task-list (tasks) repos {} rows []
        report {"store" (str store) "strategies" sources "repeats" repeats
                "mode" (if provider-factory "live" "fixture")
                "repetition_kind" (if provider-factory "independent subscription calls" "deterministic fixture replays, not independent model samples")
                "model_policy" (when provider-factory {"model" (get policy "model") "effort" (get policy "effort")})
                "activated_during_trials" False "max_requests" max-requests
                "timing" "Per-run seconds count publication and verification work, excluding time queued between them. Observation times are elapsed from study start."
                "tasks" [] "trials" rows})
  (setv by-name (dfor task task-list (get task "name") task))
  (when (is external-holdouts None) (setv external-holdouts {}))
  (when (not (and (isinstance external-holdouts dict)
                  (all (gfor [name pin] (.items external-holdouts)
                             (and (in name by-name) (isinstance pin dict))))))
    (raise (ValueError "External holdouts must map known study task names to suite pins.")))
  (.mkdir out :parents True :exist-ok False)
  (setv started (time.monotonic))
  (for [task task-list]
    (setv name (get task "name") repo (/ out name) base (seed repo task)
          (get repos name) #(repo base))
    (.append (get report "tasks") {"name" name "family" (.get task "family" name)
                                   "goal" (get task "goal") "base" base}))
  ;; Finish all model calls before putting any hidden suite in a checkout.
  (for [task task-list repeat (range 1 (+ repeats 1))
        role (if (% repeat 2) roles (reversed roles))]
    (setv [repo base] (get repos (get task "name")))
    (.append rows (publish out repo base task role (get pins role) repeat provider-factory
                    #** (if (is row-budget None) {} {"row_budget" row-budget})))
    (save-report out report))
  (for [row rows]
    (setv name (get row "task"))
    (if (and (= (get row "status") "published") (in name external-holdouts))
      (verify (get repos name 0) (get by-name name) row started
              :external-holdout (| (get external-holdouts name) {"commit" (get row "commit")}))
      (verify (get repos name 0) (get by-name name) row started))
    (save-report out report))
  (setv (get report "ranking") (rank rows task-list)
        (get report "transfer") (transfer rows (get report "tasks") pins)
        (get report "seconds") (- (time.monotonic) started))
  (save-report out report)
  report)

(defn main []
  (setv cli (argparse.ArgumentParser :description __doc__)
        modes (.add-mutually-exclusive-group cli :required True))
  (.add-argument modes "--fixture" :action "store_true")
  (.add-argument modes "--live" :action "store_true")
  (.add-argument cli "--store" :required True :type Path)
  (.add-argument cli "--out" :required True :type Path)
  (.add-argument cli "--repeats" :type int :default 2)
  (.add-argument cli "--row-tokens" :type int :help "Token grant per publication (both modes).")
  (.add-argument cli "--row-seconds" :type int :help "Optional wall-time limit for a --row-tokens grant, in seconds.")
  (.add-argument cli "--external-holdouts" :type Path
    :help "Host-owned JSON file mapping task names to pins with suite, suite_sha256, and case_ids.")
  (setv args (.parse-args cli) store (.resolve args.store) out (.resolve args.out) factory None)
  (when (and (is-not args.row-seconds None) (is args.row-tokens None))
    (.error cli "--row-seconds requires --row-tokens."))
  (when (any (gfor limit [args.row-tokens args.row-seconds] :if (is-not limit None) (<= limit 0)))
    (.error cli "Row limits must be positive integers."))
  (when (< args.repeats 2) (.error cli "--repeats must be at least 2."))
  (setv external-holdouts None)
  (when (is-not args.external-holdouts None)
    (try
      (setv external-holdouts (json.loads (.read-text args.external-holdouts :encoding "utf-8")))
      (except [error [OSError ValueError]]
        (.error cli "--external-holdouts must point to a readable JSON file.")))
    (when (not (isinstance external-holdouts dict))
      (.error cli "--external-holdouts must contain a JSON object keyed by task name.")))
  (when args.live
    (import subscription [subscription-client])
    (setv factory (fn [] (subscription-client :prompt_limit None))))
  (setv old-dir (Path.cwd) old-policy (dict policy)
        old-env (dfor key ["XDG_STATE_HOME" "GIT_CONFIG_GLOBAL" "GIT_CONFIG_NOSYSTEM"]
                  key (.get os.environ key)))
  (with [scratch (TemporaryDirectory)]
    (try
      (os.chdir scratch)
      (setv (get os.environ "XDG_STATE_HOME") (str (/ (Path scratch) "state"))
            (get os.environ "GIT_CONFIG_GLOBAL") os.devnull
            (get os.environ "GIT_CONFIG_NOSYSTEM") "1")
      (when args.live
        (setv (get policy "model") "gpt-6.2-sol" (get policy "effort") "high"))
      (study store out args.repeats factory
             :row-budget (when (is-not args.row-tokens None) #(args.row-tokens args.row-seconds))
             :external-holdouts external-holdouts)
      (finally
        (os.chdir old-dir)
        (.clear policy)
        (.update policy old-policy)
        (for [[key value] (.items old-env)]
          (if (is value None) (.pop os.environ key None) (setv (get os.environ key) value))))))
  (print (/ out "report.json")))

(when (= __name__ "__main__") (main))
