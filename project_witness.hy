"""Bind prior Git tests and checked witness programs to current-run CI evidence."""
(import hashlib json operator re subprocess)
(import types [MappingProxyType])
(import project_forms [acceptance])
(import prog_eval [compile-prog read-prog])
(import collections [namedtuple])
(import pathlib [Path])
(import git_publish [git])
(import repo_files [changed-paths read-file snapshot])

(setv Witness (namedtuple "Witness" "goal commit name source"))

(defn _oid [value label]
  (when (not (and (isinstance value str) (re.fullmatch r"(?:[0-9a-fA-F]{40}|[0-9a-fA-F]{64})" value)))
    (raise (ValueError f"Witness {label} must be a full 40- or 64-hex Git object ID.")))
  (.lower value))

(defn _test-count [result flag]
  (when (and (isinstance result dict) (is (.get result flag) True))
    (setv count (.get result "tests"))
    (when (and (is (type count) int) (> count 0)) count)))

(defn load-witness [root report-path]
  "Recover a prior test and its provenance, not proof that it works on a new base."
  (setv root (.resolve (Path root)) path (Path report-path))
  (try
    (setv report (json.loads (.read-text path :encoding "utf-8")))
    (except [error [OSError ValueError]]
      (raise (ValueError f"Cannot read witness report {path}: {error}") :from error)))
  (when (not (and (isinstance report dict) (= (.get report "status") "passed") (not (in "error" report))))
    (raise (ValueError "Witness requires a passed project report.")))
  (setv attempts (.get report "attempts")
        last (if (and (isinstance attempts list) attempts) (get attempts -1) None)
        red (_test-count (.get report "red") "failed")
        baseline (_test-count (.get report "baseline") "passed"))
  (when (not (and red (is-not baseline None) (isinstance last dict)
                  (= red (_test-count (.get last "acceptance") "passed"))
                  (= baseline (_test-count (.get last "regressions") "passed"))))
    (raise (ValueError "Witness report needs a failed red run with tests, a passed baseline, and matching passing acceptance and regressions in the last attempt.")))
  (setv goal (.get report "goal") name (.get report "test") digest (.get report "patch_sha256")
        base (_oid (.get report "base") "base") commit (_oid (.get report "commit") "published commit"))
  (when (not (and (isinstance goal str) (.strip goal) (not (in "\x00" goal))))
    (raise (ValueError "Witness report must include a nonempty goal.")))
  (when (not (and (isinstance name str) (re.fullmatch r"test_[a-z][a-z0-9_]*\.hy" name)))
    (raise (ValueError "Witness test must be a top-level test_<name>.hy module.")))
  (try
    (setv patch (.read-bytes (.with-name path "change.patch")))
    (except [error OSError]
      (raise (ValueError f"Cannot read change.patch beside {path}: {error}") :from error)))
  (when (not (and (isinstance digest str) (= (.lower digest) (.hexdigest (hashlib.sha256 patch)))))
    (raise (ValueError "change.patch SHA256 does not match the witness report.")))
  (try
    (when (!= (.split (git root "rev-list" "--parents" "-n" "1" commit)) [commit base])
      (raise (ValueError "The published commit must have exactly the reported base as its sole parent.")))
    (when (or (not (in name (changed-paths root base patch commit))) (git root "ls-tree" "-z" base "--" name))
      (raise (ValueError f"Witness test {name} must be new in change.patch and absent from the base tree.")))
    (Witness goal commit name (read-file {:snapshot (snapshot root commit)} name))
    (except [error [OSError ValueError subprocess.CalledProcessError]]
      (raise (ValueError f"Cannot verify published witness {name} and change.patch: {error}") :from error))))

(setv _WitnessPin (namedtuple "_WitnessPin" "source id retry"))

(defn _shipped [name]
  (.read-text (.with-name (Path __file__) name) :encoding "utf-8"))

(defn pin-witness [route]
  (try
    (setv pin (when (is-not route None) (route)))
    (when (is (type pin) _WitnessPin) (return pin))
    (setv source (if (is route None) (_shipped "witness.arti") pin.source)
          ident (when (is-not route None) pin.id))
    (when (!= (list (cut (read-prog source) 0 3)) ['defprog 'witness '[prior]])
      (raise (ValueError "Expected a witness program with signature [prior].")))
    (_WitnessPin source ident (_shipped "edit-retry.arti"))
    (except [error [OSError AttributeError TypeError ValueError SyntaxError]]
      (raise (ValueError f"Cannot pin witness policy: {error}") :from error))))

(defn run-retry [attempt [source None]]
  (setv form (read-prog (if (is source None) (_shipped "edit-retry.arti") source)))
  ((compile-prog form {"attempt!" attempt "none?" (fn [value] (is value None))})))

(defn _declares-preflight [forms]
  ;; A module-level do groups declarations without introducing a scope.
  (any (gfor form forms
    (and (isinstance form hy.models.Expression) (> (len form) 1)
         (cond
           (= (get form 0) 'do) (_declares-preflight (cut form 1 None))
           (= (get form 0) 'defclass)
             (do (setv index (if (isinstance (get form 1) hy.models.List) 2 1))
                 (and (> (len form) index) (= (get form index) 'FixturePreflight)))
           True False)))))

;; Witness policy may inspect proposal and red-receipt fields with get; identity still authorizes their use.
(defn prove-witness [run context propose check-test]
  (setv root (get run :checkout) report (get run :report) feedback {}
        prior (.get run ':witness) commit (getattr prior "commit" None) base (.get report "base")
        prior-handle (when (and (is-not prior None) (= prior.goal (.get context "goal")))
                       (MappingProxyType (| {"origin" "prior" "test" (str prior.name)}
                                            (if (is (type commit) str) {"commit" commit} {}))))
        latest None proof None proof-path None gap None accepted False
        trace {"attempts" [] "requests" 0 "checks" 0 "decision" "pending"}
        (get report "witness") trace)

  (defn reject [entry status message [source None]]
    (nonlocal feedback)
    (setv feedback {"test_error" message} (get entry "status") status
          rejected (.setdefault report "rejected_tests" []) (get entry "rejected_test") (len rejected))
    (when (is-not source None)
      (setv (get feedback "previous_test") source)
      (when (= (get entry "origin") "fresh")
        (setv (get feedback "previous_test_name") (get entry "test"))))
    (.append rejected feedback)
    None)

  (defn request []
    (nonlocal latest)
    (when (or (is-not proof None) (>= (get trace "requests") 2))
      (raise (ValueError "No further acceptance-test requests are available.")))
    (+= (get trace "requests") 1)
    (setv latest None entry {"origin" "fresh" "status" "requested"})
    (.append (get trace "attempts") entry)
    (setv proposal (propose feedback))
    (when (isinstance proposal ValueError)
      (return (reject entry "invalid" (str proposal))))
    (setv [name source] proposal)
    (setv (get entry "test") name (get entry "status") "proposed"
          handle (MappingProxyType {"origin" "fresh" "test" name}) latest #(handle name source entry))
    handle)

  (defn check [handle]
    (nonlocal prior-handle latest proof proof-path gap)
    (when (is-not proof None)
      (raise (ValueError "No further acceptance tests may be checked after proof.")))
    (when (is handle None) (return None))
    ;; Consume the handle before validating the path or running the test.
    (cond
      (is handle prior-handle)
        (do (setv prior-handle None name prior.name source prior.source
                  entry (| (dict handle) {"status" "proposed"}))
            (.append (get trace "attempts") entry))
      (and (is-not latest None) (is handle (get latest 0)))
        (setv [_ name source entry] latest latest None)
      True (raise (ValueError "Witness policy must check an unused host-issued test proposal.")))
    (try
      (setv [name source] (acceptance (hy.as-model `(acceptance ~name ~source)) root)
            path (/ root name)
            output (.open path "xb"))
      (except [error [ValueError FileExistsError]] (return (reject entry "invalid" (str error) source))))
    (try
      (with [file output] (.write file (.encode source)))
      (setv (get entry "status") "checking")
      (+= (get trace "checks") 1)
      (setv module (. (Path name) stem) declared False)
      (when (and (.endswith name ".hy") (in "FixturePreflight" source))
        (try
          (setv declared (_declares-preflight (hy.read-many source)))
          (except [error SyntaxError] (return (reject entry "invalid" (str error) source)))))
      (when declared
        (setv preflight (check-test (+ module ".FixturePreflight"))
              (get entry "preflight") preflight count (.get preflight "tests"))
        (when (not (and (.get preflight "passed") (is (type count) int) (> count 0)))
          (return (reject entry "preflight-failed"
                     (+ "FixturePreflight must pass at least one setup-only case on the baseline.\n"
                        (.get preflight "log" "")) source))))
      (setv red (check-test module)
            count (.get red "tests") tests (when (is (type count) int) count)
            (get entry "tests") tests (get report "red") red (get report "test") name)
      (when (and declared (get red "failed") (is-not (.get red "behavior_failed") True))
        (return (reject entry "no-behavioral-red"
                   (+ "The baseline must fail a case outside FixturePreflight.\n"
                      (.get red "log" "")) source)))
      (when (and declared (get red "failed") (is (.get red "fixture_failed") True))
        (return (reject entry "fixture-failed"
                   (+ "FixturePreflight must pass in the full baseline run.\n"
                      (.get red "log" "")) source)))
      (when (get red "failed")
        (setv gap [name (| context {"acceptance" source "failure" (get red "log")})]
              (get entry "status") "red"
              (get trace "decision") (if (= (get entry "origin") "prior") "reused" "fresh")
              proof-path path
              proof (MappingProxyType (| (dict handle) {"module" module "tests" tests "outcome" "red"}
                                         (if (is (type base) str) {"base" base} {}))))
        (return proof))
      (reject entry (if (.get red "passed") "green" "error") (get red "log") source)
      (except [error Exception]
        (setv (get entry "status") "error" (get entry "error") (str error))
        (raise))
      (finally
        (when (is proof None) (.unlink path :missing_ok True)))))

  (try
    (setv source (.get run ':witness-source))
    (when (is source None)
      (setv source (.read-text (.with-name (Path __file__) "witness.arti") :encoding "utf-8")))
    (setv witness (compile-prog (read-prog source)
                    {"request!" request "check!" check
                     "retry" (fn [attempt] (run-retry attempt (.get run ':retry-source)))
                     "get" operator.getitem "none?" (fn [value] (is value None))})
          returned (witness prior-handle))
    (when (and (is returned None) (is proof None))
      (raise (ValueError "Could not demonstrate the missing behavior in two acceptance-test attempts.")))
    (when (or (is proof None) (is-not returned proof))
      (raise (ValueError "Witness policy must return the host-issued proof.")))
    (setv accepted True)
    gap
    (except [error [SyntaxError EOFError TypeError]]
      (raise (ValueError f"Invalid witness policy: {error}") :from error))
    (finally
      (when (not accepted)
        (setv (get trace "decision") "failed")
        (when (is-not proof-path None) (.unlink proof-path :missing_ok True))))))
