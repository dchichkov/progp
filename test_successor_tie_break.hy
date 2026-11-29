(import unittest)
(import pathlib [Path])
(import tempfile [TemporaryDirectory])
(import git_publish [git])
(import plan_submission [project-caps])
(import repo_files [snapshot])

(defclass SuccessorTieBreak [unittest.TestCase]
  (defn test-selects-the-best-verified-successor-stably [self]
    (setv caps (project-caps)
          changed-files (.get caps "changed-files")
          version (get caps "version"))
    (.assertTrue self (callable changed-files)
      "Checked selectors need changed-files(base, candidate) over pinned projects.")
    (setv tie-break (get caps "tie-break")
          best (get caps "best"))

    (with [tmp (TemporaryDirectory)]
      (setv folder (Path tmp))
      (git folder "init" "-q" "-b" "main")
      (git folder "config" "user.name" "Successor Fixture")
      (git folder "config" "user.email" "fixture@progp.test")

      (defn commit [changes]
        (for [[name content] (.items changes)]
          (.write-text (/ folder name) (+ content "\n") :encoding "utf-8"))
        (git folder "add" ".")
        (git folder "-c" "commit.gpgsign=false" "commit" "-qm" "Fixture change")
        (git folder "rev-parse" "HEAD"))

      (setv pin (commit {"readings.txt" "0 -1 -1" "notes.txt" "base" "extra.txt" "base"})
            incumbent {:snapshot (snapshot folder pin)})

      (defn candidate [#* changes]
        (git folder "checkout" "-q" "--detach" pin)
        (for [edit changes] (setv revision (commit edit)))
        {:snapshot (snapshot folder revision)})

      (setv rejected (candidate {"readings.txt" "-1 4 10"})
            broad (candidate {"readings.txt" "0 -1 10"} {"notes.txt" "broad"})
            narrow (candidate {"readings.txt" "0 3 -1" "notes.txt" "temporary"}
                              {"readings.txt" "0 4 -1" "notes.txt" "base"})
            peer (candidate {"readings.txt" "0 -1 10"})
            higher (candidate {"readings.txt" "0 4 10" "notes.txt" "higher" "extra.txt" "higher"}))
      (git folder "checkout" "-q" "--detach" pin)

      ;; Verify the lower probe first, then score the two remaining probes.
      (defn verify [project]
        (setv [lower middle upper]
          (list (map int (.split (git folder "show" (+ (version project) ":readings.txt"))))))
        (when (= lower 0) (+ (int (= middle 4)) (int (= upper 10)))))

      (for [[label candidates expected]
            [["unverified is ineligible even with fewer files" [rejected broad] broad]
             ["higher verification score outranks file count" [narrow higher] higher]
             ["equal scores compare final changes against the pinned base" [broad narrow] narrow]
             ["equal scores and counts retain the first candidate" [narrow peer] narrow]
             ["reversing an exact tie reverses the winner" [peer narrow] peer]]]
        (with [(.subTest self :case label)]
          (setv rank (tie-break verify (fn [candidate] (len (changed-files incumbent candidate))))
                winner (best candidates rank))
          (.assertEqual self (version winner) (version expected))))))

  (defn test_changed_paths_across_independent_stores [self]
    (with [tmp (TemporaryDirectory)]
      (defn pin [name executable]
        (setv root (/ (Path tmp) name))
        (.mkdir root)
        (git root "init" "-q")
        (setv file (/ root "tool"))
        (.write-text file "same bytes\n")
        (.chmod file (if executable 0o755 0o644))
        (git root "add" "--" "tool")
        (git root "-c" "user.name=Fixture" "-c" "user.email=fixture@progp.test"
             "-c" "commit.gpgsign=false" "commit" "-qm" "Pin mode")
        {:snapshot (snapshot root "HEAD")})
      (setv left (pin "left" False) right (pin "right" True)
            changed (get (project-caps) "changed-files"))
      (.unlink (/ (Path tmp) "left" "tool"))
      (.assertEqual self (changed left right) ["tool"])
      (.assertEqual self (changed right left) ["tool"]))))
