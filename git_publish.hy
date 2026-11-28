(import argparse json os sqlite3 subprocess)
(import contextlib [closing])
(import pathlib [Path])
(import tempfile [TemporaryDirectory])
(import agent_forms [compile-agent read-agent source-of])
(import releases [revision])
(import signing [signer])

(setv project (. (.resolve (Path __file__)) parent))

(defn git [root #* args [data None] [env None]]
  (setv result (subprocess.run ["git" "-C" (str root) #* args] :input data :env env
                               :capture-output True :text True :encoding "utf-8"))
  (when result.returncode (raise (ValueError (.strip result.stderr))))
  (.rstrip result.stdout "\n"))

(defn experiment-base [root]
  (try
    (when (and (= (.resolve (Path root)) (Path (git root "rev-parse" "--show-toplevel")))
               (not (git root "status" "--porcelain" "--untracked-files=normal")))
      (git root "rev-parse" "--verify" "HEAD^{commit}"))
    (except [FileNotFoundError ValueError] None)))

(defn candidate-tree [root base source [path None] [mode "100644"]]
  (with [folder (TemporaryDirectory)]
    (setv env (| (dict os.environ) {"GIT_INDEX_FILE" (str (/ (Path folder) "index"))})
          blob (git root "hash-object" "-w" "--stdin" :data source))
    (git root "read-tree" base :env env)
    (git root "update-index" #* (if path ["--add"] []) "--cacheinfo" mode blob (or path "coder.arti") :env env)
    (git root "write-tree" :env env)))

(defn verify-author [root commit address]
  (when (!= (git root "show" "-s" "--format=%ae%n%ce" commit) (+ address "\n" address))
    (raise (ValueError "Commit identity differs from the expected signer.")))
  (setv header (get (.split (git root "cat-file" "commit" commit) "\n\n" 1) 0))
  (when (not (in "gpgsig -----BEGIN SSH SIGNATURE-----" (.splitlines header)))
    (raise (ValueError "Expected an SSH-signed Articoder commit.")))
  (git root #* (signer address) "verify-commit" commit))

(defn signed-commit [root base tree message address]
  (setv name (get (.split address "@") 0)
        env (| (dict os.environ) {"GIT_AUTHOR_NAME" name "GIT_AUTHOR_EMAIL" address
                                  "GIT_COMMITTER_NAME" name "GIT_COMMITTER_EMAIL" address})
        commit (git root #* (signer address True) "commit-tree" "-S" tree "-p" base
                    :env env :data (+ message "\n")))
  (verify-author root commit address)
  commit)

(defn publish-branch [root ref base tree message [address "coder@progp.test"] * [legacy False]]
  (defn existing []
    (setv refs (.splitlines (git root "for-each-ref" "--format=%(refname)" ref)))
    (when (in ref refs)
      (setv tip (git root "rev-parse" ref))
      (when (not (and (= tree (git root "show" "-s" "--format=%T" tip))
                      (= base (git root "show" "-s" "--format=%P" tip))
                      (= message (git root "show" "-s" "--format=%B" tip))))
        (raise (ValueError f"Branch already exists with different history: {ref}")))
      (when (not (and legacy (not (in "\ngpgsig " (git root "cat-file" "-p" tip)))))
        (verify-author root tip address))
      tip))
  (or (existing)
      (do (setv commit (signed-commit root base tree message address))
          (try (git root "update-ref" ref commit (* "0" (len commit)))
               (except [error ValueError] (return (or (existing) (raise error)))))
          commit)))

(defn publish! [store root run-id [legacy-base None]]
  (setv row (.fetchone (.execute store "SELECT report FROM researcher_runs WHERE id=?" [run-id])))
  (when (is row None) (raise (ValueError f"No saved researcher run {run-id}.")))
  (setv report (json.loads (get row 0))
        legacy (not (in "git_base" report))
        base-ref (if legacy legacy-base (get report "git_base")))
  (when (and legacy-base (not legacy))
    (raise (ValueError "A recorded run base cannot be overridden.")))
  (when (not base-ref)
    (raise (ValueError (if legacy "Pre-Git run: select a matching commit with --legacy-base."
                          "No clean Git base was recorded for this run."))))
  (setv base (git root "rev-parse" "--verify" "--end-of-options" (+ base-ref "^{commit}"))
        incumbent (get report "incumbent") winner (get report "winner"))
  (when (= incumbent winner) (raise (ValueError "The incumbent won. There is no change to publish.")))
  (setv parent (revision store incumbent) candidate (revision store winner))
  (when (!= [(get candidate :name) (get candidate :parent)] ["agent/coder" incumbent])
    (raise (ValueError "Winner is not a coder fork of the recorded incumbent.")))
  (when (!= (source-of (read-agent (git root "show" (+ base ":coder.arti")))) (get parent :source))
    (raise (ValueError "The coder in the base commit differs from the benchmark incumbent.")))
  (setv fork (next (gfor item (get report "forks") :if (= (.get item "revision") winner) item))
        source (.strip (get fork "source")) form (read-agent source))
  (compile-agent form)
  (when (!= (source-of form) (get candidate :source))
    (raise (ValueError "Proposal differs from the stored winner.")))
  (setv branch f"articoder/research-{run-id}-{(cut winner 0 12)}"
        scores (lfor score (get report "confirmation")
                 f"{(cut (get score "revision") 0 12)}: {(get score "solved")}/{(len (get score "trials"))} solved, {(get score "calls")} calls, estimated ${(get score "usd") :.6f}")
        message (.join "\n" [f"Publish coder from researcher run {run-id}" "" #* scores ""
                             f"Articoder-Revision: {winner}" f"Articoder-Parent: {incumbent}"
                             f"Git-Base: {base}" f"Base-Origin: {(if legacy "reconstructed" "recorded")}"])
        tree (candidate-tree root base (+ source "\n"))
        commit (publish-branch root (+ "refs/heads/" branch) base tree message
                               (.get report "identity" "researcher@progp.test") :legacy (not (in "identity" report))))
  [branch commit])

(defn main []
  (setv cli (argparse.ArgumentParser :description "Publish a selected coder on a local review branch."))
  (.add-argument cli "run" :type int)
  (.add-argument cli "--store" :type Path :default (Path "articoder.sqlite3"))
  (.add-argument cli "--legacy-base" :help "matching Git commit for a run made before Git integration")
  (setv args (.parse-args cli))
  (try
    (with [store (closing (sqlite3.connect (+ (.as-uri (.resolve args.store)) "?mode=ro") :uri True))]
      (setv [branch commit] (publish! store project args.run args.legacy_base))
      (print branch commit))
    (except [error [ValueError OSError sqlite3.Error]] (.exit cli 1 (+ (str error) "\n")))))

(when (= __name__ "__main__") (main))
