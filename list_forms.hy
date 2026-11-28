"Checked sequence operations and generalized places for work documents."
(import difflib [SequenceMatcher])
(import hy.models [Expression Integer List String])
(import work [is-work-query todo-spans])

(setv arities {'list None 'first 1 'rest 1 'nth 2 'cons 2 'append None 'subseq 3 'subst 3}
      mutations '(push pop setf)
      reads '((first (todo)) (rest (todo)) (nth 0 (todo)) (subseq (guidelines) 0 1)
              (subst 'done 'open (first (todo))) (cons "first" (list "second")) (append (list "first") (list "second")))
      writes '((push '(item open "Review mail") (todo)) (pop (todo))
               (setf (nth 0 (todo)) '(item done "Review mail"))
               (setf (subseq (guidelines) 0 0) (list "Test on a fork."))))

(defn text-value [v] (or (is (type v) str) (isinstance v String)))

(defn sequence-items [value]
  (when (not (isinstance value #(Expression List list tuple)))
    (raise (ValueError "Expected a list.")))
  (cond (and (isinstance value Expression) value (= (get value 0) 'todo)) (list (cut value 1 None))
        (and (isinstance value Expression) (= (len value) 2) (= (get value 0) 'guidelines))
          (if (text-value (get value 1)) (.splitlines (get value 1)) [])
        True (list value)))

(defn index-at [value stop]
  (when (not (and (isinstance value #(Integer int)) (not (isinstance value bool)) (<= 0 value stop)))
    (raise (ValueError "List index outside the available range.")))
  (int value))

(defn bounds [seq start end]
  (setv start (index-at start (len seq)) end (index-at end (len seq)))
  (when (> start end) (raise (ValueError "Slice end precedes its start.")))
  [start end])

(defn list-call [op args]
  (setv arity (get arities op))
  (when (and (is-not arity None) (!= (len args) arity)) (raise (ValueError f"Wrong arity for {op}.")))
  (cond (= op 'list) (list args)
        (= op 'append)
          (do (setv seqs (lfor seq args (sequence-items seq)))
              (when (> (sum (map len seqs)) 131072) (raise (ValueError "List exceeds the work document limit.")))
              (lfor seq seqs x seq x))
        (= op 'cons) [(get args 0) #* (sequence-items (get args 1))]
        (= op 'subst)
          (do (setv [new old tree] args)
              (defn walk [node]
                (cond (= node old) new
                      (isinstance node #(Expression List list)) ((type node) (map walk node))
                      True node))
              (walk tree))
        (= op 'nth) (do (setv seq (sequence-items (get args 1))) (get seq (index-at (get args 0) (- (len seq) 1))))
        True (do (setv seq (sequence-items (get args 0)))
                 (cond (= op 'first) (next (iter seq) None)
                       (= op 'rest) (cut seq 1 None)
                       True (do (setv [start end] (bounds seq #* (cut args 1 None))) (cut seq start end))))))

(defn parse-place [expr]
  "Return the document, selector, indices and RHS before granting a write."
  (setv [op #* args] expr)
  (when (!= (len args) (if (= op 'pop) 1 2)) (raise (ValueError f"Wrong arity for {op}.")))
  (setv place (if (= op 'push) (get args 1) (get args 0)) kind op indices []
        rhs (cond (= op 'push) (get args 0) (= op 'setf) (get args 1)))
  (when (and (= op 'setf) (isinstance place Expression) place)
    (cond (and (= (get place 0) 'nth) (= (len place) 3))
            (setv kind 'nth indices [(get place 1)] place (get place 2))
          (and (= (get place 0) 'subseq) (= (len place) 4))
            (setv kind 'subseq indices (cut place 2 None) place (get place 1))))
  (when (not (in place '((todo) (guidelines)))) (raise (ValueError "Writable places are the full todo and guidelines lists, their nth entries and subseq ranges.")))
  [(get place 0) kind indices rhs])

(defn entry-lines [doc value]
  (when (= doc 'guidelines)
    (when (not (and (text-value value) (<= (len (.splitlines value)) 1)
                    (= (str value) (.rstrip value "\r\n"))))
      (raise (ValueError "A guideline entry is one line of text.")))
    (return [value]))
  (when (and (isinstance value Expression) (= (len value) 2) (= (get value 0) 'note)
             (text-value (get value 1))) (return (.splitlines (get value 1))))
  (when (not (and (isinstance value Expression) (= (len value) 3) (= (get value 0) 'item)
                  (in (get value 1) '(open done)) (text-value (get value 2)) (.strip (get value 2))))
    (raise (ValueError "Expected (item open|done \"text\") or (note \"text\").")))
  (.splitlines (+ (if (= (get value 1) 'done) "- [x] " "- [ ] ") (get value 2))))

(defn render-edit [doc text kind indices value]
  (setv lines (.splitlines text True) contents (.splitlines text)
        spans (if (= doc 'todo) (todo-spans contents) (lfor [i line] (enumerate contents) #(i (+ i 1) line)))
        before (lfor [_ _ entry] spans entry) n (len before)
        [lo hi] (cond (= kind 'push) [0 0] (= kind 'pop) [0 (min 1 n)]
                      (= kind 'nth) (do (setv i (index-at (get indices 0) (- n 1))) [i (+ i 1)])
                      (= kind 'subseq) (bounds before #* indices) True [0 n])
        entries (cond (= kind 'pop) [] (in kind '(push nth)) [value] True (sequence-items value))
        entries (lfor v entries :do (entry-lines doc v) (if (= doc 'guidelines) (str v) v))
        desired (+ (cut before 0 lo) entries (cut before hi None))
        result (cond (= kind 'pop) (next (iter before) None) (= kind 'push) desired True value))
  (when (= desired before) (return [text result]))
  (setv newline (if (in "\r\n" text) "\r\n" "\n"))
  ;; Map equal entries back to their original bytes, including their Markdown markers.
  (for [[tag a b c d] (reversed (.get-opcodes (SequenceMatcher None (cut before lo hi) entries)))
        :if (!= tag "equal")]
    (setv start (+ lo a) stop (+ lo b) new (cut entries c d)
          anchor (cond (< start stop) (get spans (- stop 1) 1)
                       (< start n) (get spans start 0) True (len lines)))
    (defn chunk [v] (lfor line (entry-lines doc v) (+ line newline)))
    (setv extra (lfor v (cut new (- stop start) None) line (chunk v) line))
    (when extra
      (when (and anchor (not (.endswith (get lines (- anchor 1)) #("\n" "\r"))))
        (+= (get lines (- anchor 1)) newline))
      (setv (cut lines anchor anchor) extra))
    (for [i (reversed (range start stop))]
      (setv [j k _] (get spans i) pos (- i start)
            (cut lines j k) (if (< pos (len new)) (chunk (get new pos)) []))))
  (setv updated (.join "" lines))
  (when (or (> (len (.encode updated)) 131072) (in "\x00" updated))
    (raise (ValueError "A work document must fit the 128 KiB text limit.")))
  (setv actual (if (= doc 'todo) (lfor [_ _ v] (todo-spans (.splitlines updated)) v) (.splitlines updated)))
  (when (!= actual desired) (raise (ValueError "These entries cannot be represented losslessly in the document.")))
  [updated result])

(defn literal-form [form]
  (or (isinstance form #(Integer String))
      (and (isinstance form Expression) form (in (get form 0) [#* arities 'quote]))))

(defn compile-value [form operand]
  (cond (isinstance form String) (fn [repo env] (str form))
        (isinstance form Integer) (fn [repo env] (int form))
        True
          (do (setv [op #* args] form)
              (when (= op 'quote)
                (when (!= (len args) 1) (raise (ValueError "Quote takes one datum.")))
                (return (fn [repo env] (get args 0))))
              (setv count (get arities op))
              (when (and (is-not count None) (!= count (len args))) (raise (ValueError f"Wrong arity for {op}.")))
              (setv getters (lfor arg args (operand arg)))
              (fn [repo env] (list-call op (lfor f getters (f repo env)))))))

(defn is-list-query [form]
  (and (isinstance form Expression) form (in (get form 0) arities)))

(defn read-value [form read]
  (defn operand [arg]
    (cond (is-work-query arg) (fn [repo env] (read arg))
          (literal-form arg) (compile-value arg operand)
          True (raise (ValueError "Expected a work query or list data."))))
  ((operand form) {} {}))

(defn compile-write [form operand]
  (setv [doc kind indices rhs] (parse-place form) positions (lfor i indices (operand i))
        value (when (is-not rhs None) (operand rhs)))
  (defn run [repo env]
    (setv write (.get repo ':write-work) base (.get repo ':snapshot))
    (when (not write) (raise (ValueError "Editing work requires a writable project fork.")))
    (write repo base doc kind (lfor f positions (f repo env)) (when value (value repo env))))
  run)
