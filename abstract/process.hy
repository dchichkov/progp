(import hy)
(import hy.models [Integer String])
(import operator [lt])
(import mail [matches?])
(import prog [Unsolved prog])
(import self_edit [seed writer shift gap-at-three one-edit-goal])

(defn active [history]
  "Pin the revision and form at the end of a nonempty, append-only history."
  #((- (len history) 1) (get history -1)))

(defn deploy! [history base form]
  "Append the form if the pinned revision is still active."
  (when (!= base (get (active history) 0))
    (raise (ValueError "Active revision changed.")))
  (.append history form)
  form)

(defn develop! [history judge edit fuel]
  (setv [base form] (active history)
        successor (prog form judge edit fuel))
  (deploy! history base successor))

(defn all-judges [#* judges]
  (defn judge [form]
    (for [check judges]
      (setv evidence (check form))
      (when (is-not evidence None)
        (return evidence)))
    None)
  judge)

(defn ab-judge [baseline trial better?]
  "Measure the baseline once. Compare each candidate using (better? candidate baseline)."
  (setv baseline-result (trial baseline))
  (defn judge [form]
    (setv candidate-result (trial form))
    (if (better? candidate-result baseline-result)
        None
        {:baseline baseline-result :candidate candidate-result}))
  judge)

(defn writer-example []
  (defn review [form]
    (when (not (matches? '(fn [form gap] (shift form (min gap _))) form))
      '(review "Change only the edit limit.")))
  (defn trial [form]
    ;; Measure the gap after one edit toward f(0) = 4.
    (setv edit (hy.eval form)
          candidate (edit seed 4))
    (abs (- 4 ((hy.eval candidate) 0))))

  (setv writers [writer]
        [_ baseline] (active writers)
        targets [seed])
  (develop! writers (all-judges one-edit-goal review (ab-judge baseline trial lt))
    (hy.eval baseline) 1)
  (develop! targets gap-at-three (hy.eval (get (active writers) 1)) 1)
  #(writers targets))

(defn advance! [history judge guard]
  "Run the active development form on itself, then check its successor with guard."
  (setv [base form] (active history)
        develop (hy.eval form)
        successor (develop form judge))
  (when (is (guard successor) None)
    (deploy! history base successor)))

(setv development '(fn [form judge] (prog form judge shift 1)))

(defn step-at-three [form]
  (setv gap (gap-at-three form))
  (when (is-not gap None)
    (if (> gap 0) 1 -1)))

(defn two-edit-goal [form]
  (try
    (gap-at-three ((hy.eval form) seed step-at-three))
    (except [Unsolved] 1)))

(setv review-rubric "Judge the elegance shown in the finished work.

1. What does the work aim to do for its audience, and how well does it succeed?
2. Simplify one detail in your mind. What is gained or lost? Credit complexity for what it makes possible.
3. If the maker were unknown and the style out of fashion, what would still hold up?

Return one sentence grounded in a specific detail, followed by a score from 1 to 10.
")

(defn review-judge [assess minimum-score]
  "Call (assess form review-rubric) for a (review sentence score) form.
  Return the review as evidence when its score falls short."
  (when (not (and (in (type minimum-score) [int Integer]) (<= 1 minimum-score 10)))
    (raise (ValueError "Minimum review score must be an integer from 1 to 10.")))
  (fn [form]
    (setv evidence (assess form review-rubric))
    (when (not (matches? '(review _ _) evidence))
      (raise (ValueError "Expected a (review sentence score) form.")))
    (setv [_ sentence score] evidence)
    (when (not (and (isinstance sentence String) (.strip sentence)
                    (isinstance score Integer) (<= 1 score 10)))
      (raise (ValueError "A review needs a sentence and an integer score from 1 to 10.")))
    (when (< score minimum-score) evidence)))

(defn demo []
  (setv [writers targets] (writer-example)
        [revision successor] (active writers))
  (print "Active writer revision" revision (hy.repr successor))
  (print "Target after one edit" (hy.repr (get (active targets) 1)))

  (setv processes [development])
  (advance! processes two-edit-goal two-edit-goal)
  (setv [revision successor] (active processes)
        repaired ((hy.eval successor) seed step-at-three))
  (print "Active development revision" revision (hy.repr successor))
  (print "Target after two edits" (hy.repr repaired)))

(defn host-process-example []
  "Finish the second process before replying to the first."
  (defn ask [x]
    #("waiting" #("score" x)
      (fn [score]
        (if (is score None)
          #("failed" "score declined")
          #("done" score)))))
  (defn answer [state]
    (setv [_ [_ x] resume] state)
    (resume (* 2 x)))

  (setv first (ask 4)
        second (ask 9)
        third (ask 0))
  #(#("first" (cut first 0 2))
    #("second" (answer second))
    #("first" (answer first))
    #("third" ((get third 2) None))))

(when (= __name__ "__main__")
  (demo)
  (for [[name view] (host-process-example)]
    (print name #* view)))
