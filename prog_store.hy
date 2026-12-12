"""Checked defprog revisions on a releases.open-store connection.

Space operations that touch SQLite belong to the connection owner. A pinned
Revision contains only immutable revision data and a compiled callable; it
never consults the connection or the active route when invoked.

In Space source, a literal stored-revision reference yields a checked callable.
Commit and load resolve literal IDs, including transitive references, in the
same store without consulting active routes. Missing dependencies fail before
execution, and the compiled caller works after the connection closes. An
existing lexical or capability binding named stored-revision still takes
precedence. This pins the referenced checked revisions, not the behavior of
host capabilities, whose bindings come from the Space compiling them.
"""

(import threading)
(import contextvars [copy_context])
(import collections [namedtuple])
(import types [MappingProxyType])
(import weakref [WeakValueDictionary])

(import hy releases)
(import abstract.mail [lower-template-edit])
(import prog_eval [compile-prog read-prog closure-source _signature _register-checked-wrapper])
(import releases [replace-subtree])


(defn _lisp [form]
  (.removeprefix (hy.repr form) "'"))


(setv _Revision (namedtuple "_Revision" "id source program params parent runner"))

(defclass Revision [_Revision]
  "A callable snapshot of one stored program revision."
  (setv __slots__ #())

  (defn [property] form [self]
    ;; Return a fresh model so its reader metadata cannot alias the handle.
    (read-prog self.source))

  (defn __call__ [self #* args #** kwargs]
    (self.runner #* args #** kwargs)))


(_register-checked-wrapper Revision (fn [rev] rev.runner))


;; Revision is a public namedtuple: its type alone doesn't attest that its
;; runner belongs to its ID. Remember issued pairs without retaining closures.
(setv _issued-runners (WeakValueDictionary))

(defn _issue [ident source program params parent runner]
  (setv rev (Revision ident source program params parent runner)
        (get _issued-runners #(ident (id runner))) runner)
  rev)

(defn stored-revision? [rev]
  (and (is (type rev) Revision) (is (type rev.id) str) (callable rev.runner)
       (is (.get _issued-runners #(rev.id (id rev.runner))) rev.runner)))


(defn _require-revision [rev]
  (when (not (isinstance rev Revision))
    (raise (ValueError "Expected a revision handle."))))


(defclass Space []
  "Commit, pin, and activate checked programs using an owner-thread connection."

  (defn __init__ [self db caps [fuel 4096]]
    (when (not (and (is (type fuel) int) (>= fuel 0)))
      (raise (ValueError "fuel must be a nonnegative integer.")))
    (setv self._db db
          self._fuel fuel
          self._owner (threading.current-thread)
          self._caps (MappingProxyType (dict caps))
          self._policies {}))

  (defn [property] caps [self]
    self._caps)

  (defn _require-owner [self]
    (when (is-not (threading.current-thread) self._owner)
      (raise (RuntimeError "This SQLite program space belongs to another thread."))))

  (defn _revision-resolver [self]
    ;; Share dependencies within one compilation, not across separate loads.
    (setv pinned {} loading (set))
    (defn resolve [ident]
      (when (in ident loading)
        (raise (ValueError (+ "Cyclic stored revision dependency: " ident))))
      (when (not (in ident pinned))
        (.add loading ident)
        (try
          (setv (get pinned ident)
                (self._pin (releases.invocation-revision self._db ident read-prog) resolve))
          (finally (.remove loading ident))))
      (get pinned ident))
    resolve)

  (defn _compile [self form [resolve None]]
    (compile-prog form (dict self._caps) :fuel self._fuel :resolve-revision
      (if (is resolve None) (self._revision-resolver) resolve)))

  (defn _stored [self rev]
    (_require-revision rev)
    (setv row (releases.invocation-revision self._db rev.id read-prog))
    (when (!= rev.source (get row :source))
      (raise (ValueError "Revision handle does not match the stored source.")))
    row)

  (defn _pin [self row [resolve None]]
    (setv form (get row :form)
          [program params _] (_signature form))
    (when (!= #(program params) #((get row :name) (tuple (map str (get row :params)))))
      (raise (ValueError "Stored signature does not match the defprog form.")))
    (_issue (get row :id) (get row :source) program params (get row :parent)
              (self._compile form resolve)))

  (defn commit [self form [parent None]]
    "Validate source or a form, then intern it as a root or a compatible child."
    (self._require-owner)
    (setv source (_lisp (if (isinstance form str) (read-prog form) form))
          parsed (read-prog source)
          [program params _] (_signature parsed)
          parent-id None)
    (when (is-not parent None)
      (setv base (self._stored parent))
      (when (!= #(program params) #((get base :name) (tuple (map str (get base :params)))))
        (raise (ValueError "Parent belongs to a different program or ordered signature.")))
      (setv parent-id (get base :id)))
    ;; Compile the exact stored representation before writing a revision row.
    (setv run (self._compile parsed)
          ident (releases.intern-revision! self._db program (list params) source parent-id))
    (_issue ident source program params parent-id run))

  (defn load [self ident]
    (self._require-owner)
    (self._pin (releases.invocation-revision self._db ident read-prog)))

  (defn fork [self rev [n None]]
    "Return the same snapshot, or n distinct handles sharing its code. No SQLite access."
    (_require-revision rev)
    (when (is n None) (return rev))
    (when (or (not (isinstance n int)) (isinstance n bool) (< n 0))
      (raise (ValueError "Fork count must be a nonnegative integer.")))
    (lfor _ (range n) (Revision #* rev)))

  (defn edit [self rev path [old Ellipsis] [new Ellipsis]]
    "Commit an indexed guarded replacement or a unique (template-edit pattern replacement)."
    (self._require-owner)
    (setv form (get (self._stored rev) :form))
    (cond
      (and (is old Ellipsis) (is new Ellipsis))
        (setv [path old new] (lower-template-edit form path))
      (or (is old Ellipsis) (is new Ellipsis))
        (raise (TypeError "An indexed edit requires both old and new forms.")))
    (self.commit (replace-subtree form path old new) rev))

  (defn diff [self left right]
    "Return the structural edits from left to right."
    (self._require-owner)
    (releases.form-diff (get (self._stored left) :form)
                        (get (self._stored right) :form)))

  (defn merge [self left right]
    "Merge two stored revisions without changing any active route."
    (self._require-owner)
    (setv left-id (get (self._stored left) :id)
          right-id (get (self._stored right) :id))
    (when (= left-id right-id) (return (self.load left-id)))
    (setv preview (releases.merge-preview self._db left-id right-id)
          base (get preview :base)
          conflicts (get preview :conflicts))
    (when (= base left-id) (return (self.load right-id)))
    (when (= base right-id) (return (self.load left-id)))
    (when conflicts
      (setv paths (lfor conflict conflicts (get conflict :path)))
      (raise (ValueError f"Merge conflicts at subtree paths: {paths}")))
    ;; Distinct branches need a new revision even if their merged source
    ;; matches an existing revision. Validate exactly what will be stored.
    (setv source (_lisp (get preview :form))
          parsed (read-prog source)
          [program params _] (_signature parsed)
          run (self._compile parsed)
          ident (releases.intern-merge-revision! self._db program (list params)
                                                 source left-id right-id))
    (_issue ident source program params left-id run))

  (defn history [self rev]
    "Return the pinned revision ID and its ancestors in lineage order."
    (self._require-owner)
    (releases.lineage self._db (get (self._stored rev) :id)))

  (defn operations [self]
    "Return explicit revision capabilities for a checked program."
    (import prog_library [default-develop])
    (defn source [value [name None]]
      "Read a revision's form or export a checked fn under an explicit name."
      (if (is name None)
        (do
          (_require-revision value)
          value.form)
        (read-prog (closure-source value name))))
    (defn version [rev]
      (_require-revision rev)
      rev.id)
    (defn pmap [work values]
      "Map in input order on the SQLite owner thread, isolating each branch's context."
      (self._require-owner)
      (lfor value values (.run (copy_context) work value)))
    {"source" source "version" version "fork" self.fork "pmap" pmap
     "commit" (fn [parent form] (self.commit form parent))
     "edit" self.edit "diff" self.diff "merge" self.merge
     "history" self.history "develop" (default-develop)})

  (defn authorize [self environment program suite-id predicate]
    "Configure a host predicate for a route. It must return True on a passing revision."
    (self._require-owner)
    (when (not (and (all (gfor value [environment program suite-id]
                          (and (isinstance value str) value)))
                    (callable predicate)))
      (raise (ValueError "Expected a route, a suite ID, and a callable predicate.")))
    (setv (get self._policies #(environment program)) #(suite-id predicate)))

  (defn activate [self environment rev expected]
    "Check the exact stored revision, then atomically swap the route if still current."
    (self._require-owner)
    (when (not (or (is expected None) (and (isinstance expected str) expected)))
      (raise (ValueError "Expected the current revision ID or None.")))
    (setv db self._db
          row (self._stored rev)
          ident (get row :id)
          program (get row :name)
          route #(environment program)
          policy (.get self._policies route))
    (when (is policy None)
      (raise (ValueError "No evaluator is authorized for this route.")))
    (when (!= expected (releases.version db environment program))
      (raise (ValueError "Active revision changed. Refresh before activating.")))

    ;; Never trust a supplied handle's callable or use cached evidence to skip
    ;; the evaluator. Run host code outside the database write transaction.
    (setv [suite-id predicate] policy)
    (when (is-not (predicate (self._pin row)) True)
      (raise (ValueError "The authorized evaluator did not pass this revision.")))
    (when (is-not (.get self._policies route) policy)
      (raise (ValueError "Route authorization changed during evaluation.")))

    (setv definition (releases.encode {"kind" "checked-defprog/v1"
                                       "program" program "suite" suite-id})
          results (releases.encode [{"group" "predicate" "cases" 1 "failures" []}]))
    (when db.in-transaction
      (raise (RuntimeError "Activation requires an idle SQLite connection.")))
    (with [db]
      (.execute db "BEGIN IMMEDIATE")
      (setv current (releases.version db environment program))
      (when (!= expected current)
        (raise (ValueError "Active revision changed. Refresh before activating.")))
      (.execute db "INSERT OR IGNORE INTO checks(revision,suite,definition,passed,results)
                    VALUES (?,?,?,1,?)" [ident suite-id definition results])
      (setv check (.fetchone (.execute db "SELECT definition,passed FROM checks
                                           WHERE revision=? AND suite=?" [ident suite-id])))
      (when (!= check #(definition 1))
        (raise (ValueError "The suite ID conflicts with an existing check record.")))
      (when (!= current ident)
        (.execute db "INSERT INTO deployments(environment,program,previous,revision,suite,action)
                      VALUES (?,?,?,?,?,'deploy')" [environment program current ident suite-id])))
    ident)

  (defn active [self environment program]
    "Return a pinned handle for the current route, or None if it is empty."
    (self._require-owner)
    (setv ident (releases.version self._db environment program))
    (when (is-not ident None)
      (self.load ident))))
