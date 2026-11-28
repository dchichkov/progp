"""Checked defprog revisions on a releases.open-store connection.

Space operations that touch SQLite belong to the connection owner. A pinned
Revision contains only immutable revision data and a compiled callable; it
never consults the connection or the active route when invoked.
"""

(import threading)
(import collections [namedtuple])
(import types [MappingProxyType])

(import hy releases)
(import hy.models [Expression List Sequence Symbol])
(import prog_eval [compile-prog])


(defn _lisp [form]
  (.removeprefix (hy.repr form) "'"))


(defn _read-one [source]
  (setv forms (list (hy.read-many source)))
  (when (!= (len forms) 1)
    (raise (ValueError "Expected exactly one defprog form.")))
  (get forms 0))


(defn _signature [form]
  (when (not (and (isinstance form Expression) (>= (len form) 4)
                  (isinstance (get form 0) Symbol) (= (get form 0) 'defprog)
                  (isinstance (get form 1) Symbol) (isinstance (get form 2) List)))
    (raise (ValueError "Expected (defprog name [params] body ...).")))
  (setv params (get form 2))
  (when (not (all (gfor param params (isinstance param Symbol))))
    (raise (ValueError "Expected parameter names to be symbols.")))
  (setv names (tuple (map str params)))
  (when (!= (len names) (len (set names)))
    (raise (ValueError "Parameter names must be distinct.")))
  #((str (get form 1)) names))


(setv _Revision (namedtuple "_Revision" "id source program params parent runner"))

(defclass Revision [_Revision]
  "A callable snapshot of one stored program revision."
  (setv __slots__ #())

  (defn [property] form [self]
    ;; Return a fresh model so its reader metadata cannot alias the handle.
    (hy.read self.source))

  (defn __call__ [self #* args #** kwargs]
    (self.runner #* args #** kwargs)))


(defn _replace-subtree [form path old new]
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
  (when (!= (_lisp node) (_lisp old))
    (raise (ValueError "Expected old form does not match the stored subtree.")))
  (setv replacement new)
  (for [[container index] (reversed ancestors)]
    (setv children (list container)
          (get children index) replacement
          options (dfor key (getattr container "_extra_kwargs" #())
                        key (getattr container key))
          replacement ((type container) children #** options)))
  replacement)


(defclass Space []
  "Commit, pin, and activate checked programs using an owner-thread connection."

  (defn __init__ [self db caps]
    (setv self._db db
          self._owner (threading.current-thread)
          self._caps (MappingProxyType (dict caps))
          self._policies {}))

  (defn [property] caps [self]
    self._caps)

  (defn _require-owner [self]
    (when (is-not (threading.current-thread) self._owner)
      (raise (RuntimeError "This SQLite program space belongs to another thread."))))

  (defn _compile [self form]
    ;; Give the compiler its own copy of the frozen capability bindings.
    (compile-prog form (dict self._caps)))

  (defn _stored [self rev]
    (when (not (isinstance rev Revision))
      (raise (ValueError "Expected a revision handle.")))
    (setv row (releases.invocation-revision self._db rev.id))
    (when (!= rev.source (get row :source))
      (raise (ValueError "Revision handle does not match the stored source.")))
    row)

  (defn _pin [self row]
    (setv form (get row :form)
          [program params] (_signature form))
    (when (!= #(program params) #((get row :name) (tuple (map str (get row :params)))))
      (raise (ValueError "Stored signature does not match the defprog form.")))
    (Revision (get row :id) (get row :source) program params (get row :parent)
              (self._compile form)))

  (defn commit [self form [parent None]]
    "Validate source or a form, then intern it as a root or a compatible child."
    (self._require-owner)
    (setv source (_lisp (if (isinstance form str) (_read-one form) form))
          parsed (_read-one source)
          [program params] (_signature parsed)
          parent-id None)
    (when (is-not parent None)
      (setv base (self._stored parent))
      (when (!= #(program params) #((get base :name) (tuple (map str (get base :params)))))
        (raise (ValueError "Parent belongs to a different program or ordered signature.")))
      (setv parent-id (get base :id)))
    ;; Compile the exact stored representation before writing a revision row.
    (setv run (self._compile parsed)
          ident (releases.intern-revision! self._db program (list params) source parent-id))
    (Revision ident source program params parent-id run))

  (defn load [self ident]
    (self._require-owner)
    (self._pin (releases.invocation-revision self._db ident)))

  (defn fork [self rev [n None]]
    "Return the same snapshot, or n distinct handles sharing its code. No SQLite access."
    (when (not (isinstance rev Revision))
      (raise (ValueError "Expected a revision handle.")))
    (when (is n None) (return rev))
    (when (or (not (isinstance n int)) (isinstance n bool) (< n 0))
      (raise (ValueError "Fork count must be a nonnegative integer.")))
    (lfor _ (range n) (Revision #* rev)))

  (defn edit [self rev path old new]
    "Commit a guarded subtree replacement. Paths are zero-based; [] is the root."
    (self._require-owner)
    (setv row (self._stored rev)
          form (_replace-subtree (get row :form) path old new))
    (self.commit (_lisp form) rev))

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
