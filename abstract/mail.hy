(import contextlib [contextmanager])
(import hy)
(import collections.abc [Mapping])
(import hy.models [Expression Sequence Symbol])

(defn -hole? [form]
  (and (isinstance form Expression) (= (len form) 2)
       (= (get form 0) '?) (isinstance (get form 1) Symbol)))

(defn -options [form]
  (dfor key form._extra_kwargs key (getattr form key)))

(defn -same-literal? [left right]
  (if (isinstance left Sequence)
    (and (is (type left) (type right)) (= (-options left) (-options right))
         (= (len left) (len right))
         (all (gfor [a b] (zip left right) (-same-literal? a b))))
    (= left right)))

(defn -bind! [bindings name value]
  (-same-literal? (.setdefault bindings name value) value))

(defn -match? [pattern form bindings]
  (cond
    (= pattern '_) True
    (and (is-not bindings None) (-hole? pattern))
      (-bind! bindings (get pattern 1) form)
    (isinstance pattern Sequence)
      (and (is (type pattern) (type form)) (= (len pattern) (len form))
           (or (is bindings None) (= (-options pattern) (-options form)))
           (all (gfor [p f] (zip pattern form) (-match? p f bindings))))
    True (= pattern form)))

(defn matches? [pattern form]
  "The symbol _ matches one form. All other structure is literal."
  (-match? pattern form None))

(defn match-template [pattern form]
  "Return the (? name) bindings, or None on mismatch."
  (setv bindings {})
  (when (-match? pattern form bindings) bindings))

(defn fill-template [pattern assignments]
  "Fill named holes from a mapping or pairs; inserted forms are literal data."
  (setv bindings {})
  (for [[name value] (if (isinstance assignments Mapping) (.items assignments) assignments)]
    (when (not (-bind! bindings name value))
      (raise (ValueError (+ "Conflicting assignments for " (str name))))))
  (defn fill [form]
    (cond
      (-hole? form) (get bindings (get form 1))
      (isinstance form Sequence) (do
        (setv children (lfor child form (fill child)))
        (if (all (gfor [old new] (zip form children) (is old new)))
          form
          ((type form) children #** (-options form))))
      True form))
  (fill pattern))

(defn lower-template-edit [form change]
  "Resolve a template edit to [path expected replacement] without modifying form."
  (when (not (and (isinstance change Expression) (= (len change) 3)
                  (= (get change 0) 'template-edit)))
    (raise (ValueError "Expected (template-edit pattern replacement).")))
  (setv [_ pattern replacement] change hits [])
  (defn visit [node path]
    (setv bindings (match-template pattern node))
    (when (is-not bindings None)
      (when hits
        (raise (ValueError f"Ambiguous template edit: matches at {(get hits 0 0)} and {path}.")))
      (.append hits [path node bindings]))
    (when (isinstance node Sequence)
      (for [[index child] (enumerate node)]
        (visit child [#* path index]))))
  (visit form [])
  (when (not hits) (raise (ValueError "No match for template edit.")))
  (setv [[path node bindings]] hits)
  (try [path node (fill-template replacement bindings)]
       (except [error KeyError]
         (raise (ValueError f"Unbound replacement hole: {error}")))))

(defn mailbox [address]
  {:address address :log [] :listeners []})

(defn where [box pattern] #(box (hy.as-model pattern)))

(defn read-since [view cursor]
  (setv [box pattern] view  log (get box :log)  end (len log))
  (when (not (and (is (type cursor) int) (<= 0 cursor end)))
    (raise (ValueError "Cursor must be an offset in this mailbox.")))
  [(lfor notice (cut log cursor end) :if (matches? pattern (get notice -1)) notice) end])

(defn [contextmanager] subscribe! [view [cursor None]]
  "Deliver into this turn context while subscribed. A supplied cursor resumes a view."
  (setv [box _] view  listeners (get box :listeners)
        context {:notices [] :cursor (if (is cursor None) (len (get box :log)) cursor)})
  (defn wake []
    (setv [batch end] (read-since view (get context :cursor)))
    (.extend (get context :notices) batch)
    (setv (get context :cursor) end))
  (wake)
  (.append listeners wake)
  (try (yield context) (finally (.remove listeners wake))))

(defn send! [box sender body [in-reply-to None]]
  (setv log (get box :log)
        ident (hy.as-model `(id ~(get box :address) ~(+ (len log) 1))))
  (.append log (hy.as-model `(notice ~ident :from ~sender :in-reply-to ~in-reply-to :body ~body)))
  (for [wake (get box :listeners)] (wake))
  ident)
