"""Resolve host-granted failed attempts against the current pinned edit scope."""
(import hashlib json)
(import pathlib [Path])
(import project_forms [edits read-response])

(defn parse-edit [source]
  (read-response source :agents True :lists True :project-edits True))

(defn _checked [receipt passed]
  (and (isinstance receipt dict) (is (.get receipt "passed") passed)
       (is (type (.get receipt "tests")) int) (> (get receipt "tests") 0)))

(defn _failed [attempt]
  (setv green (.get attempt "acceptance"))
  (or (_checked green False)
      (and (_checked green True) (_checked (.get attempt "regressions") False))))

(defn _load [grant run selected test-name]
  ;; For legacy reports the host attests the repository; the commit alone is not authority.
  (setv repository (.resolve (Path (get grant "repository")))
        current (get run :report) index (get grant "attempt"))
  (when (or (!= repository (.resolve (Path (get run :snapshot :root))))
            (is-not (type index) int) (< index 0)) (return None))
  (setv report (json.loads (.read-text (Path (get grant "report")) :encoding "utf-8")))
  (when (not (and (in (.get report "status") ["failed" "passed"])
                  (= (.get report "repository" (str repository)) (str repository))
                  (= (get report "base") (get current "base"))
                  (= (get report "identity") (get current "identity")))) (return None))
  (setv attempts (get report "attempts") attempt (get attempts index))
  (when (not (_failed attempt)) (return None))
  (setv source (get attempt "edits") proposal (parse-edit source) parents [])
  (when (= (get proposal 0) 'amend)
    (if (in "draft_parents" attempt)
      (setv parents (get attempt "draft_parents"))
      (do (when (= index 0) (return None))
          (setv previous (get attempts (- index 1)))
          (when (not (_failed previous)) (return None))
          (setv parents [(get previous "edits")]))))
  ;; Reconstruct in memory through the same path, anchor and amendment checks as live CI.
  (setv draft (edits proposal (get run :checkout) selected test-name :history (lfor p parents (parse-edit p))))
  (when (!= (set draft) (set (get attempt "files"))) (return None))
  (setv evidence {"identity" (get report "identity") "base" (get report "base") "attempt" index
                  "parents" parents "edits" source "files" draft}
        address (.hexdigest (hashlib.sha256 (.encode (json.dumps [(str repository) evidence] :sort_keys True)))))
  (| evidence {"digest" address}))

(defn offers [run selected test-name]
  (setv result {})
  (for [grant (or (.get run ':attempt-grants) [])]
    (try
      (setv evidence (_load grant run selected test-name))
      (when evidence (setv (get result (get evidence "digest")) evidence))
      ;; A rejected grant contributes neither source nor source-bearing diagnostics.
      (except [[OSError ValueError TypeError AttributeError KeyError IndexError SyntaxError]] None)))
  result)
