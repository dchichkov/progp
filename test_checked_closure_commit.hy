(import os.path unittest)
(import contextlib [closing])
(import tempfile [TemporaryDirectory])
(import releases)
(import prog_store [Space])

(defn call-ok [test f #* args]
  (try
    (f #* args)
    (except [err Exception]
      (.fail test (.format "Unexpected exception: {!r}" err)))))

(defn spaces [test db]
  (setv adjust (fn [x] (+ x 4))
        writer (Space db {"adjust" adjust})
        caps (.operations writer))
  (for [name ["source" "commit" "version"]]
    (.assertTrue test (callable (.get caps name)) name))
  (setv (get caps "adjust") adjust)
  #(writer (Space db caps)))

(defn check-round-trip [test caller-form program]
  (with [directory (TemporaryDirectory)]
    (setv path (os.path.join directory "checked.sqlite3"))
    (with [db (closing (releases.open-store path))]
      (setv [writer callers] (spaces test db)
            seed (call-ok test writer.commit "(defprog seed [x] (adjust x))")
            caller (call-ok test callers.commit caller-form)
            ident (call-ok test caller seed))
      (.assertIsInstance test ident str)
      (setv initial (call-ok test writer.load ident))
      (.assertEqual test initial.program program)
      (.assertEqual test (call-ok test initial 9) 13))
    (with [db (closing (releases.open-store path))]
      (setv rebound (Space db {"adjust" (fn [x] (- x 12))})
            loaded (call-ok test rebound.load ident))
      (.assertEqual test loaded.program program)
      (for [x [9 -2]]
        (.assertEqual test (call-ok test loaded x) (- x 12)))
      (with [(.assertRaisesRegex test Exception "adjust")]
        (.load (Space db {}) ident)))))

(defn check-rejection [test caller-form error diagnostic]
  (with [directory (TemporaryDirectory)]
    (with [db (closing (releases.open-store (os.path.join directory "checked.sqlite3")))]
      (setv [_ callers] (spaces test db)
            caller (call-ok test callers.commit caller-form)
            before db.total-changes)
      (with [(.assertRaisesRegex test error diagnostic)]
        (caller (object)))
      (.assertEqual test db.total-changes before "Rejected source must not write a revision"))))

(defclass FixturePreflight [unittest.TestCase]
  (defn test_existing_revision_source_can_be_committed_and_reloaded [self]
    (check-round-trip self
      "(defprog publish [rev] (version (commit None (source rev))))"
      "seed"))

  (defn test_existing_source_rejects_a_non_handle [self]
    (check-rejection self
      "(defprog publish [item] (version (commit None (source item))))"
      ValueError "(?i)revision handle")))

(defclass CheckedClosureCommitTests [unittest.TestCase]
  (defn test_stored_caller_commits_lifted_and_load_rebinds_adjust [self]
    (check-round-trip self
      "(defprog publish [rev] (version (commit None (source (fn [x] (adjust x)) \"lifted\"))))"
      "lifted"))

  (defn test_opaque_capture_is_rejected_before_writing [self]
    (check-rejection self
      "(defprog publish [item] (version (commit None (source (fn [x] (adjust item)) \"lifted\"))))"
      #(TypeError ValueError) "(?i)capture.*item")))
