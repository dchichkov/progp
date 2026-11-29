(import unittest hy)
(import contextlib [closing contextmanager])
(import inspect [signature])
(import pathlib [Path])
(import tempfile [TemporaryDirectory])
(import hy.models [Expression])
(import harness_evolution [fixture-successor public-plan strategy-ops])
(import prog_eval [read-prog])
(import prog_store [Space])
(import project_forms [edits])
(import releases [open-store])

(setv project (. (.resolve (Path __file__)) parent)
      filename "project-strategy.arti"
      strategies [["fixtures/project-strategy-baseline.arti" [3 2]]
                  [filename [4 2 3]]]
      old '(select!)
      direct (hy.as-model `(select! (quote ~(public-plan "value.hy"))))
      successor (hy.as-model
        `(if (= (goal) "Bound the reading to the inclusive range from zero to ten.")
           (if (contains? files "value.hy") (select! (quote ~(public-plan "value.hy"))) (select!))
           (select!))))

(defn [contextmanager] setup []
  (with [tmp (TemporaryDirectory)]
    (setv root (.resolve (Path tmp)))
    (with [db (closing (open-store (/ root "revisions.sqlite3")))]
      ;; The strategy must compile, but its capabilities are never called.
      (setv space (Space db (dfor op strategy-ops op (fn [#* args] None)))
            emit (.commit space '(defprog emit-edit [change] change)))
      (yield [root db space emit]))))

(defn install [root path]
  (setv text (+ ";; Keep this literal (select!) and the blank line below.\n\n"
                (.decode (.read-bytes (/ project path)))))
  (.write-bytes (/ root filename) (.encode text))
  text)

(defn request [#* args]
  (hy.as-model `(edits (edit-form ~filename ~@args))))

(defn stage [root text form]
  (get (edits form root {filename text} "test_named_strategy_edit.hy") filename))

(defn subtree-span [text indices]
  (setv node (read-prog text))
  (for [index indices] (setv node (get node index)))
  (setv lines (.splitlines text True)
        start (+ (sum (map len (cut lines 0 (- node.start-line 1)))) (- node.start-column 1))
        stop (+ (sum (map len (cut lines 0 (- node.end-line 1)))) node.end-column))
  [node start stop])

(defn with-subtree [text indices replacement]
  (setv [_ start stop] (subtree-span text indices))
  (+ (cut text 0 start) (.removeprefix (hy.repr replacement) "'") (cut text stop None)))

(defn assert-splice [test original staged indices replacement]
  (setv [_ old-start old-stop] (subtree-span original indices)
        [actual new-start new-stop] (subtree-span staged indices))
  (test.assertEqual actual replacement)
  (test.assertEqual (cut staged 0 new-start) (cut original 0 old-start))
  (test.assertEqual (cut staged new-stop None) (cut original old-stop None)))

(defclass FixturePreflight [unittest.TestCase]
  (defn test-real-strategies-with-indexed-edits [self]
    (with [[root db space emit] (setup)]
      (for [[path indices] strategies]
        (with [(self.subTest :source path)]
          (setv text (install root path)
                [node _start _stop] (subtree-span text indices)
                base (.commit space text)
                response (emit (request indices old successor)))
          (self.assertEqual node old)
          (setv staged (stage root text response)
                child (.edit space base indices old successor))
          (assert-splice self text staged indices successor)
          (self.assertEqual child.form (read-prog staged))
          (self.assertEqual child.parent base.id)
          (self.assertEqual (.read-bytes (/ root filename)) (.encode text)))))))

(defclass NamedStrategyEdit [unittest.TestCase]
  (defn template-from [self space emit base]
    (setv response (emit (fixture-successor base)))
    (self.assertIsInstance response Expression)
    (self.assertEqual (len response) 2)
    (self.assertEqual (get response 0) 'edits)
    (setv entry (get response 1))
    (self.assertIsInstance entry Expression)
    (self.assertEqual (len entry) 3
      "The harness must emit (edit-form filename (template-edit old new)), not a numeric path.")
    (self.assertEqual (get entry 0) 'edit-form)
    (self.assertEqual (get entry 1) (hy.models.String filename))
    (setv transform (get entry 2))
    (self.assertIsInstance transform Expression)
    (self.assertEqual (len transform) 3)
    (self.assertEqual (get transform 0) 'template-edit)
    (try
      (.bind (signature space.edit) base transform)
      (except [TypeError] (self.fail "Space.edit must accept a pinned revision and a template edit.")))
    [response transform])

  (defn test-one-emitted-edit-works-on-both-pinned-strategies [self]
    (with [[root db space emit] (setup)]
      (setv [initial-path _] (get strategies 0)
            base-text (install root initial-path)
            [response transform] (self.template-from space emit (.commit space base-text)))
      (for [[path indices] strategies]
        (with [(self.subTest :source path)]
          (setv text (install root path)
                base (.commit space text)
                staged (stage root text response)
                child (.edit space base transform))
          (assert-splice self text staged indices successor)
          (self.assertEqual child.form (read-prog staged))
          (self.assertEqual child.parent base.id)
          (self.assertEqual (.read-bytes (/ root filename)) (.encode text))
          ;; Bind the actual quoted plan and carry it into the replacement.
          (setv capture (emit '(template-edit
            (if (= (goal) (? task))
              (if (contains? files "value.hy") (select! (? plan)) (select!))
              (select!))
            (select! (? plan)))))
          (.write-bytes (/ root filename) (.encode staged))
          (setv simplified (stage root staged (request capture))
                simplified-child (.edit space child capture))
          (assert-splice self staged simplified indices direct)
          (self.assertEqual simplified-child.form (read-prog simplified))))))

  (defn test-rejections-do-not-write [self]
    (with [[root db space emit] (setup)]
      (setv [path indices] (get strategies 0)
            text (install root path)
            base (.commit space text)
            [response transform] (self.template-from space emit base))
      (for [[replacement diagnostic]
            [['(if (= (goal) "") (select!) (select!)) "(?i)ambig|multiple"]
             [direct "(?i)stale|no match|not found|zero"]]]
        (with [(self.subTest :diagnostic diagnostic)]
          (setv changed (with-subtree text indices replacement)
                pinned (.commit space changed)
                before (list (.iterdump db)))
          (.write-bytes (/ root filename) (.encode changed))
          (with [(self.assertRaisesRegex ValueError diagnostic)]
            (stage root changed response))
          (with [(self.assertRaisesRegex ValueError diagnostic)]
            (.edit space pinned transform))
          (self.assertEqual (.read-bytes (/ root filename)) (.encode changed))
          (self.assertEqual (list (.iterdump db)) before)))
      (setv drift (+ text "\n;; Changed after selection.\n"))
      (.write-bytes (/ root filename) (.encode drift))
      (with [(self.assertRaisesRegex ValueError "changed since selection")]
        (stage root text response))
      (self.assertEqual (.read-bytes (/ root filename)) (.encode drift))
      (setv before (list (.iterdump db)))
      (with [(self.assertRaises ValueError)]
        (.edit space base '(template-edit (select!) (unregistered-test-operation))))
      (self.assertEqual (list (.iterdump db)) before))))
