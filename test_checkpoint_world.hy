"""Exercise the checkpoint CLI across independent processes."""

(import json signal sqlite3 subprocess sysconfig unittest)
(import contextlib [closing])
(import pathlib [Path])
(import tempfile [TemporaryDirectory])

(setv root (. (.resolve (Path __file__)) parent)
      python3 (/ (Path (sysconfig.get-path "scripts")) "python3"))

(defn readonly [path]
  (closing (sqlite3.connect (+ (.as-uri (.resolve path)) "?mode=ro") :uri True)))

(defn spent [path ident]
  ;; Read the raw claim bit even when a version mismatch prevents inspection.
  (with [db (readonly path)]
    (get (.fetchone (.execute db "SELECT spent FROM live_checkpoints WHERE id = ?" [ident])) 0)))

(defclass CheckpointWorldTests [unittest.TestCase]
  (defn setUp [self]
    (setv folder (TemporaryDirectory) self.folder (Path folder.name)
          self.db (/ self.folder "world.sqlite3"))
    (.addCleanup self folder.cleanup))

  (defn cli [self db command #* args [status 0]]
    (setv child (subprocess.run
      [(str python3) "-B" "-m" "hy" "checkpoint_world.hy" command "--db" (str db)
       #* (map str args)]
      :cwd root :capture-output True :text True :timeout 30))
    (.assertEqual self child.returncode status (+ child.stdout child.stderr))
    (json.loads child.stdout))

  (defn test_process_loss_and_single_recovery [self]
    ;; Kill the owner while its original suspension and SQLite connection are live.
    (setv worker #[hy[
      (import os signal sys)
      (import checkpoint_world [begin-world skill-space])
      (import live_world [contracts])
      (import live_checkpoint [Checkpoints])
      (import prog_checkpoint [freeze])
      (import releases [open-store])
      (setv db (open-store (get sys.argv 1)) skills (skill-space db True)
            journal (Checkpoints db) trace [] [app pending] (begin-world db trace))
      (print (.save journal app.id (freeze pending app.runner) trace
                    (get contracts pending.request.name 0)) :flush True)
      (os.kill (os.getpid) signal.SIGKILL)
      ]hy]
          child (subprocess.run [(str python3) "-B" "-m" "hy" "-c" worker (str self.db)]
                    :cwd root :capture-output True :text True :timeout 30))
    (.assertEqual self child.returncode (- signal.SIGKILL) child.stderr)
    (setv ident (.strip child.stdout)
          report (.cli self self.db "inspect" "--id" ident)
          checkpoint (get report "checkpoint"))
    (.assertEqual self (get report "id") ident)
    (.assertEqual self (get checkpoint "name") "clamp")
    (.assertEqual self (get checkpoint "args") [12])
    (.assertIsNotNone self (get checkpoint "site"))
    (.assertGreater self (get checkpoint "fuel") 0)
    (.assertEqual self (get report "effects") [["tick!"]])
    (.assertEqual self (get report "contract")
      "Clamp the integer x to the inclusive range 0 through 10.")
    (.assertEqual self (spent self.db ident) 0)
    (setv baseline (.cli self (/ self.folder "uninterrupted.sqlite3") "run")
          recovered (.cli self self.db "recover" "--id" ident))
    (.assertEqual self recovered baseline)
    (.assertEqual self (.count (get recovered "effects") ["tick!"]) 1)
    (.assertEqual self (spent self.db ident) 1)
    (setv rejected (.cli self self.db "recover" "--id" ident :status 1))
    (.assertIn self "already been spent" (get rejected "error")))

  (defn test_preview_and_promotion [self]
    (setv ident (get (.cli self self.db "save") "id")
          baseline (.cli self (/ self.folder "uninterrupted.sqlite3") "run")
          bad (.cli self self.db "preview" "--id" ident "--variant" "bad")
          bad-trial (get bad "preview" "candidate")
          bad-path (/ self.folder "bad.json"))
    (.assertIs self (get bad-trial "evaluation" "passed") False)
    (.assertNotEqual self (get bad-trial "result") (get baseline "result"))
    (.assertNotEqual self (get bad-trial "effects") (get baseline "effects"))
    (.write-text bad-path (json.dumps bad) :encoding "utf-8")
    (setv rejected (.cli self self.db "promote" "--id" ident "--preview" bad-path :status 1))
    (.assertIn self "must pass both simulation and evaluation" (get rejected "error"))

    (setv good (.cli self self.db "preview" "--id" ident "--variant" "good")
          proof (get good "preview")
          good-path (/ self.folder "good.json"))
    (for [side ["previous" "candidate"]]
      (.assertEqual self (get proof side "result") (get baseline "result") side)
      (.assertEqual self (get proof side "effects") (get baseline "effects") side))
    (with [(.subTest self :check "candidate evaluation")]
      (.assertIs self (get proof "candidate" "evaluation" "passed") True))
    (setv audit (.cli self self.db "inspect" "--id" ident))
    (.assertFalse self (get audit "spent"))
    (.assertEqual self (get audit "effects") [["tick!"]])
    (.assertEqual self (lfor entry (get audit "candidates") (get entry "candidate_id"))
                       [(get bad "candidate") (get good "candidate")])
    (setv forged (json.loads (json.dumps good)))
    (setv (get forged "preview" "candidate" "result") -1)
    (.write-text good-path (json.dumps forged))
    (.assertIn self "does not match" (get (.cli self self.db "promote" "--id" ident
                                          "--preview" good-path :status 1) "error"))
    (.write-text good-path (json.dumps good) :encoding "utf-8")
    (setv promoted (.cli self self.db "promote" "--id" ident "--preview" good-path))
    (.assertEqual self (get promoted "active") (get good "candidate"))
    (setv stale (.cli self self.db "promote" "--id" ident "--preview" good-path :status 1))
    (.assertIn self "stale" (get stale "error"))
    (.assertEqual self (spent self.db ident) 0))

  (defn test_wrong_version_on_copy_is_rejected_before_claim [self]
    (setv ident (get (.cli self self.db "save") "id")
          copied (/ self.folder "wrong-version.sqlite3"))
    (with [source (readonly self.db) target (closing (sqlite3.connect copied))]
      (.backup source target)
      (with [target]
        (setv changed (.execute target
          "UPDATE live_checkpoints SET version = version + 1 WHERE id = ?" [ident]))
        (.assertEqual self changed.rowcount 1)))
    (setv rejected (.cli self copied "recover" "--id" ident :status 1))
    (.assertIn self "Incompatible checkpoint version" (get rejected "error"))
    (.assertEqual self (spent copied ident) 0)
    (.assertEqual self (spent self.db ident) 0)))

(when (= __name__ "__main__") (unittest.main))
