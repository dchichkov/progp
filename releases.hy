(import difflib hashlib hy json sqlite3)
(import collections [namedtuple])
(import hy.models [Expression List Sequence Symbol])
(import programs [read-revision evaluate compile-form])

(defn encode [value]
  (json.dumps value :separators #("," ":") :ensure-ascii True))

(defn address [value]
  (.hexdigest (hashlib.sha256 (.encode (encode value)))))

(setv RevisionRef (namedtuple "RevisionRef" "id"))

(defn revision-id [program names source parent]
  (address ["revision/v1" program names source parent]))

(defn open-store [path]
  (setv store (sqlite3.connect path :timeout 10))
  (.execute store "PRAGMA foreign_keys = ON")
  (.executescript store "
    CREATE TABLE IF NOT EXISTS revisions (
      id TEXT PRIMARY KEY, program TEXT NOT NULL, params TEXT NOT NULL,
      source TEXT NOT NULL, parent TEXT REFERENCES revisions(id));
    CREATE TABLE IF NOT EXISTS merge_parents (
      revision TEXT NOT NULL PRIMARY KEY REFERENCES revisions(id),
      parent TEXT NOT NULL REFERENCES revisions(id));
    CREATE TABLE IF NOT EXISTS checks (
      revision TEXT REFERENCES revisions(id), suite TEXT, definition TEXT NOT NULL,
      passed INTEGER NOT NULL, results TEXT NOT NULL, PRIMARY KEY (revision, suite));
    CREATE TABLE IF NOT EXISTS deployments (
      seq INTEGER PRIMARY KEY, environment TEXT NOT NULL, program TEXT NOT NULL,
      previous TEXT REFERENCES revisions(id), revision TEXT NOT NULL, suite TEXT NOT NULL,
      action TEXT NOT NULL, FOREIGN KEY (revision, suite) REFERENCES checks(revision, suite));
    CREATE INDEX IF NOT EXISTS routes ON deployments(environment, program, seq);")
  store)

(defn revision [store ident [read-source hy.read]]
  (setv row (.fetchone (.execute store "SELECT program,params,source,parent FROM revisions WHERE id=?" [ident])))
  (when (is row None) (raise (ValueError f"Unknown revision {ident}")))
  (setv [program params source parent] row)
  {:id ident :name program :params (lfor param (json.loads params) (Symbol param))
   :form (read-source source) :source source :parent parent})

(defn _require-compatible-parent [store program names parent]
  (setv base (revision store parent))
  (when (!= [program names] [(get base :name) (list (map str (get base :params)))])
    (raise (ValueError "Parent belongs to a different program or signature."))))

(defn intern-revision! [store program names source parent]
  (when (is-not parent None)
    (_require-compatible-parent store program names parent))
  (setv ident (revision-id program names source parent))
  (with [store]
    (.execute store "INSERT OR IGNORE INTO revisions VALUES (?,?,?,?,?)"
              [ident program (encode names) source parent]))
  ident)

(defn intern-merge-revision! [store program names source left right]
  "Intern validated merge source with two ordered parents in one transaction."
  (when (= left right)
    (raise (ValueError "A merge revision needs two distinct parents.")))
  (for [parent [left right]]
    (_require-compatible-parent store program names parent))
  ;; Separate from the linear address, even if the same source was committed
  ;; as an ordinary child of either parent.
  (setv ident (address ["merge-revision/v1" program names source left right]))
  (when store.in-transaction
    (raise (RuntimeError "Writing a merge requires an idle SQLite connection.")))
  (with [store]
    (.execute store "BEGIN IMMEDIATE")
    (.execute store "INSERT INTO revisions VALUES (?,?,?,?,?) ON CONFLICT(id) DO NOTHING"
              [ident program (encode names) source left])
    (.execute store "INSERT INTO merge_parents(revision,parent) VALUES (?,?)
                    ON CONFLICT(revision) DO NOTHING" [ident right]))
  ident)

(defn commit! [store goal candidate [parent None]]
  (setv program (get goal :name) params (get goal :params)
        source (cond (isinstance candidate dict) (get candidate :source)
                     (isinstance candidate str) candidate
                     True (.removeprefix (hy.repr candidate) "'"))
        parsed (read-revision source params :lifecycle True))
  (when (in :error parsed) (raise (ValueError (get parsed :error))))
  (setv source (.removeprefix (hy.repr (get parsed :form)) "'")
        names (list (map str params)))
  (when (and (isinstance candidate dict) (in :parent candidate))
    (when (or (is parent None) (!= (hy.read (get candidate :parent)) (get (revision store parent) :form)))
      (raise (ValueError "Candidate was forked from a different parent."))))
  (intern-revision! store program names source parent))

(setv Suite (namedtuple "Suite" "name program params groups"))

(defn make-suite [name goal groups]
  (setv params (tuple (map str (get goal :params))) checks [] seen (set))
  (for [[label cases] groups]
    (setv cases (tuple (gfor [args expected] cases #((tuple args) expected))))
    (when (or (not cases) (in label seen)) (raise (ValueError f"Empty or duplicate check group {label}")))
    (for [[args expected] cases]
      (when (or (!= (len args) (len params)) (not (all (gfor value [#* args expected] (is (type value) int)))))
        (raise (ValueError f"Invalid integer test case in {label}"))))
    (.add seen label)
    (.append checks #(label cases)))
  (when (not checks) (raise (ValueError "A suite needs at least one check group.")))
  (Suite name (get goal :name) params (tuple checks)))

(defmacro deftests [name goal #* groups]
  (for [group groups]
    (when (not (and (isinstance group hy.models.Expression) (= (len group) 2)
                    (isinstance (get group 0) hy.models.Symbol)))
      (raise (ValueError "Use (group-name cases) for each check group."))))
  `(setv ~name (hy.I.releases.make-suite ~(str name) ~goal
                [~@(lfor [label cases] groups `[~(str label) ~cases])])))

(defn suite-id [suite] (address ["min-max-ci/v1" suite]))

(defn _ancestry [store ident]
  "Collect reachable revisions and their immediate parents, primary side first."
  (setv graph {} pending (if (is ident None) [] [ident]))
  (while pending
    (setv current (.pop pending))
    (when (in current graph) (continue))
    (setv row (.fetchone (.execute store
                "SELECT r.parent, m.parent FROM revisions AS r
                 LEFT JOIN merge_parents AS m ON m.revision = r.id WHERE r.id = ?"
                [current])))
    (when (is row None) (raise (ValueError f"Unknown revision {current}")))
    (setv parents (lfor parent row :if (is-not parent None) parent)
          (get graph current) parents)
    (.extend pending (reversed parents)))
  graph)

(defn lineage [store ident]
  "Return each reachable revision once, including ident, primary side first."
  (list (_ancestry store ident)))

(defn common-ancestor [store left right]
  "Return the unique nearest shared revision, None if unrelated, or raise on ambiguity."
  (setv ancestors (_ancestry store left)
        shared (.intersection (set ancestors) (_ancestry store right))
        older (set))
  ;; Since every ancestor of a shared revision is also shared, any non-base
  ;; revision is the immediate parent of at least one other shared revision.
  (for [ident shared]
    (.update older (get ancestors ident)))
  (setv bases (sorted (.difference shared older)))
  (when (> (len bases) 1)
    (raise (ValueError f"Revisions have ambiguous nearest merge bases: {bases}")))
  (when bases (get bases 0)))

(defn invocation-revision [store ident [read-source hy.read]]
  (when (or (not (isinstance ident str)) (not ident))
    (raise (ValueError "Expected a stored revision ID.")))
  (revision store ident read-source))

(defn invocation-args [candidate args]
  (when (not (and (isinstance args #(list tuple))
                  (= (len args) (len (get candidate :params)))
                  (all (gfor value args (is (type value) int)))))
    (raise (ValueError "Expected one integer argument per stored parameter.")))
  (list args))

(defn compile-invocation [candidate]
  (setv parsed (read-revision (get candidate :source)))
  (when (in :error parsed)
    (raise (ValueError (get parsed :error))))
  (compile-form (get parsed :form) (get candidate :params) :lifecycle False))

(defn checkpoint-invocation [store ident args]
  "Capture a pure invocation at entry, before evaluating its body."
  (setv candidate (invocation-revision store ident)
        saved-args (invocation-args candidate args))
  (compile-invocation candidate)
  {"revision" (get candidate :id) "args" saved-args})

(defn resume-invocation [store checkpoint [replacement None]]
  "Replay from entry on the pinned revision or a compatible descendant."
  (when (not (and (isinstance checkpoint dict)
                  (in "revision" checkpoint) (in "args" checkpoint)))
    (raise (ValueError "Expected an invocation checkpoint with revision and args.")))
  (setv ident (get checkpoint "revision")
        base (invocation-revision store ident)
        params (get base :params)
        args (invocation-args base (get checkpoint "args"))
        run (compile-invocation base))
  (when (and (is-not replacement None) (!= replacement ident))
    (setv target (invocation-revision store replacement))
    (when (or (!= (get target :name) (get base :name))
              (!= (get target :params) params))
      (raise (ValueError "Replacement has a different program or ordered signature.")))
    (when (not (in ident (lineage store replacement)))
      (raise (ValueError "Replacement is not a descendant of the pinned revision.")))
    (setv run (compile-invocation target)))
  (run (dict (zip params args)) None))

(defn revision-diff [store left right]
  "Return the shared base ID and ordered unified patches from it to each tip."
  (setv base (common-ancestor store left right))
  (when (is base None)
    (raise (ValueError "Revisions have no common ancestor.")))
  (setv original (.splitlines (get (revision store base) :source)))
  (defn patch [tip label]
    (list (difflib.unified-diff original
      (.splitlines (get (revision store tip) :source))
      :fromfile "base" :tofile label :lineterm "")))
  {:base base :left (patch left "left") :right (patch right "right")})

(defn evidence [store ident]
  (lfor [sid definition passed results] (.execute store
          "SELECT suite,definition,passed,results FROM checks WHERE revision=? ORDER BY suite" [ident])
    {:suite sid :definition (json.loads definition) :passed (bool passed) :groups (json.loads results)}))

(defn target-id [target]
  (when (not (isinstance target RevisionRef))
    (raise (ValueError "Expected a revision reference such as self.")))
  target.id)

(defn same-form-shape? [old new]
  (and (isinstance old #(Expression List)) (is (type old) (type new))
       (= (len old) (len new))))

(defn form-diff [before after]
  (setv edits [])
  (defn walk [old new path]
    (when (!= old new)
      (if (same-form-shape? old new)
          (for [[index [left right]] (enumerate (zip old new))]
            (walk left right [#* path index]))
          (.append edits {:path path :before old :after new}))))
  (walk before after [])
  edits)

(defn replace-subtree [form path old new]
  "Replace a subtree only if it matches old. Paths are zero-based; [] is the root."
  (when (not (isinstance path #(list tuple)))
    (raise (ValueError "Expected a sequence of subtree indices.")))
  (setv node form ancestors [])
  (for [index path]
    (when (or (not (isinstance index int)) (isinstance index bool) (< index 0))
      (raise (ValueError "Subtree indices must be nonnegative integers.")))
    (when (not (isinstance node Sequence))
      (raise (ValueError "Subtree path descends through a leaf.")))
    (when (>= index (len node))
      (raise (ValueError "Subtree index is out of range.")))
    (.append ancestors #(node index))
    (setv node (get node index)))
  ;; Compare Lisp forms, not Python equality (e.g. a symbol isn't a string).
  (when (!= (.removeprefix (hy.repr node) "'") (.removeprefix (hy.repr old) "'"))
    (raise (ValueError "Expected old form does not match the stored subtree.")))
  (setv replacement new)
  (for [[container index] (reversed ancestors)]
    (setv children (list container)
          (get children index) replacement
          options (dfor key (getattr container "_extra_kwargs" #())
                        key (getattr container key))
          replacement ((type container) children #** options)))
  replacement)

(defn revise-subtree! [store revision-id path expected-old replacement]
  "Commit a guarded subtree replacement as a child of revision-id."
  (setv base (invocation-revision store revision-id)
        edited (replace-subtree (get base :form) path expected-old replacement))
  (commit! store base (.removeprefix (hy.repr edited) "'") revision-id))

(defn merge-preview [store left right]
  "Preview the merge of two stored revision IDs without writing to the store.

  Return :base (the nearest shared revision ID), :form (a parsed Hy form
  when clean, None otherwise), and :conflicts (empty when clean). Unrelated
  roots raise ValueError. Disjoint edits combine and identical edits coalesce.
  As in form-diff, a type or arity change replaces the whole subtree.
  Overlaps are reported once at the outermost replaced path, with :path,
  :base, :left and :right subtrees in depth-first child-index order. Paths
  are zero-based, include the operator, and use [] for the root. The preview
  is structural only; it does not validate, commit or deploy the result."
  (setv base (common-ancestor store left right))
  (when (is base None)
    (raise (ValueError "Revisions have no common ancestor.")))
  (setv conflicts [])
  (defn walk [old a b path]
    (cond
      (= a b) a
      (= old a) b
      (= old b) a
      (and (same-form-shape? old a) (same-form-shape? old b))
        ((type old) (lfor [i [child x y]] (enumerate (zip old a b))
                     (walk child x y [#* path i])))
      True (do
             (.append conflicts {:path path :base old :left a :right b})
             old)))
  (setv merged (walk (get (revision store base) :form)
                     (get (revision store left) :form)
                     (get (revision store right) :form) []))
  {:base base :form (if conflicts None merged) :conflicts conflicts})

(defn introspection [store ident proposals]
  (defn lookup [target]
    (setv key (target-id target))
    (if (in key proposals) (get proposals key) (revision store key)))
  (defn source [target] (get (lookup target) :form))
  (defn parent [target]
    (setv key (get (lookup target) :parent))
    (when key (RevisionRef key)))
  (defn diff [before after]
    (form-diff (when (is-not before None) (source before)) (source after)))
  (defn reports [target]
    (lfor report (evidence store (target-id target))
      {:suite (get report :suite) :passed (get report :passed)
       :groups (lfor group (get report :groups)
                 {:name (get group "group") :cases (get group "cases") :failures (len (get group "failures"))})}))
  {:self (RevisionRef ident) 'source source 'parent parent 'diff diff 'evidence reports})

(defn inspect-revision [store ident expression]
  (revision store ident)
  (setv parsed (read-revision expression :lifecycle True))
  (when (in :error parsed) (raise (ValueError (get parsed :error))))
  (setv run (compile-form (get parsed :form) [] :lifecycle True :inspect-only True))
  (run {} (introspection store ident {})))

(defn execution-context [store ident suite [environment None]]
  (setv checking (is environment None) sid (suite-id suite) proposals {}
        goal {:name suite.program :params (lfor name suite.params (Symbol name))})
  (defn propose [target form]
    (setv parent (target-id target))
    (when (not checking) (return (RevisionRef (commit! store goal form parent))))
    (setv child (revision-id suite.program suite.params (.removeprefix (hy.repr form) "'") parent)
          (get proposals child) {:form form :parent parent})
    (RevisionRef child))
  (defn check [target]
    (setv requested (target-id target))
    (if checking
      {:status (if (= requested ident) :running :deferred) :revision requested :suite sid}
      (ci! store requested suite)))
  (defn deploy [target]
    (setv requested (target-id target))
    (when (not checking) (deploy! store environment requested suite ident))
    target)
  (| (introspection store ident proposals) {'revise! propose 'ci! check 'deploy! deploy}))

(defn ci! [store ident suite]
  (setv candidate (revision store ident) params (get candidate :params))
  (when (!= [suite.program suite.params] [(get candidate :name) (tuple (map str params))])
    (raise (ValueError "Suite belongs to a different program or signature.")))
  (setv results [] context (execution-context store ident suite))
  (for [[label cases] suite.groups]
    (setv failures (evaluate candidate {:name suite.program :params params :examples cases} context))
    (.append results {"group" label "cases" (len cases) "failures" failures}))
  (setv passed (not (any (gfor group results (get group "failures")))))
  (with [store]
    (.execute store "INSERT OR IGNORE INTO checks VALUES (?,?,?,?,?)"
              [ident (suite-id suite) (encode suite) passed (encode results)]))
  {:passed passed :status (if passed :passed :failed) :revision ident :suite (suite-id suite) :groups results})

(defn version [store environment program]
  (setv row (.fetchone (.execute store "SELECT revision FROM deployments
    WHERE environment=? AND program=? ORDER BY seq DESC LIMIT 1" [environment program])))
  (when row (get row 0)))

(defn deployments [store environment program]
  (.fetchall (.execute store "SELECT action,previous,revision,suite FROM deployments
    WHERE environment=? AND program=? ORDER BY seq" [environment program])))

(defn switch! [store environment ident suite expected action]
  (setv program suite.program sid (suite-id suite))
  (with [store]
    (.execute store "BEGIN IMMEDIATE")
    (setv check (.fetchone (.execute store "SELECT passed FROM checks WHERE revision=? AND suite=?"
                                    [ident sid])))
    (when (!= check #(1)) (raise (ValueError "This revision needs a passing run of this test suite.")))
    (setv current (version store environment program))
    (when (!= expected current) (raise (ValueError "Active revision changed. Refresh before deploying.")))
    (when (and (= action "rollback") (not (.fetchone (.execute store
                "SELECT 1 FROM deployments WHERE environment=? AND program=? AND revision=? LIMIT 1"
                [environment program ident]))))
      (raise (ValueError "Rollback target has never been active in this environment.")))
    (when (!= ident current)
      (.execute store "INSERT INTO deployments(environment,program,previous,revision,suite,action)
                       VALUES (?,?,?,?,?,?)" [environment program current ident sid action])))
  ident)

(defn deploy! [store environment ident suite expected]
  (switch! store environment ident suite expected "deploy"))

(defn rollback! [store environment ident suite expected]
  (switch! store environment ident suite expected "rollback"))

(defmacro defrelease [name environment suite]
  (setv store (hy.gensym "store") ident (hy.gensym "revision") expected (hy.gensym "expected")
        checks (hy.gensym "suite"))
  `(defn ~name [~store ~ident ~expected]
     (setv ~checks ~suite)
     (hy.I.releases.ci! ~store ~ident ~checks)
     (hy.I.releases.deploy! ~store ~environment ~ident ~checks ~expected)))

(defn pin [store environment program]
  (setv route (.fetchone (.execute store "SELECT d.revision,c.definition FROM deployments d
    JOIN checks c ON c.revision=d.revision AND c.suite=d.suite
    WHERE d.environment=? AND d.program=? ORDER BY d.seq DESC LIMIT 1" [environment program])))
  (when (is route None) (raise (ValueError f"No active revision of {program} in {environment}")))
  (setv [ident definition] route candidate (revision store ident) params (get candidate :params)
        [suite-name _ _ groups] (json.loads definition)
        suite (make-suite suite-name candidate groups) context (execution-context store ident suite environment)
        run (compile-form (get candidate :form) params :lifecycle True))
  (fn [#* args]
    (when (!= (len args) (len params)) (raise (TypeError "Wrong argument count.")))
    (when (not (all (gfor value args (is (type value) int)))) (raise (TypeError "Expected integer arguments.")))
    (run (dict (zip params args)) context)))
