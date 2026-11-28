(import contextlib [contextmanager])
(import hy)
(import hy.models [Sequence])

(defn matches? [pattern form]
  "The symbol _ matches one form. All other structure is literal."
  (cond
    (= pattern '_) True
    (isinstance pattern Sequence)
      (and (is (type pattern) (type form)) (= (len pattern) (len form))
           (all (map matches? pattern form)))
    True (= pattern form)))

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
