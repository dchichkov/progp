"Project source views for chat and the project coder."
(import difflib os re stat subprocess)
(import contextlib [ExitStack])
(import pathlib [Path])
(import tempfile [TemporaryDirectory])
(import hy)
(import hy.models [Integer String])
(import git_publish [git publish-branch])
(import repo_files [read-file snapshot])

(defn source-path? [name]
  (and (.endswith name #(".hy" ".arti" ".py" ".md"))
       (all (gfor part (.split name "/") (and part (not (.startswith part ".")))))))

(defn git-paths [root #* args]
  (setv data (subprocess.check-output ["git" "-C" root #* args]))
  (sfor item (.split data b"\0") :if item path [(os.fsdecode item)] :if (source-path? path) path))

(defn work-files [root]
  (sfor name (git-paths root "ls-files" "-z" "--cached" "--others" "--exclude-standard")
        path [(/ root name)] :if (and (= (.resolve path) path) (.is-file path)) name))

(defn changed-files [root base]
  (| (git-paths root "diff" "--no-renames" "--name-only" "-z" base "--")
     (git-paths root "ls-files" "--others" "--exclude-standard" "-z")))

(defn work-blob [root name]
  ;; Open relative to each parent descriptor so a concurrent link swap cannot redirect a read.
  (with [stack (ExitStack)]
    (setv flags (| os.O_RDONLY os.O_NOFOLLOW) parts (.split name "/")
          parent (os.open root (| flags os.O_DIRECTORY)))
    (stack.callback os.close parent)
    (for [part (cut parts 0 -1)]
      (setv parent (os.open part (| flags os.O_DIRECTORY) :dir_fd parent))
      (stack.callback os.close parent))
    (with [stream (os.fdopen (os.open (get parts -1) (| flags os.O_NONBLOCK) :dir_fd parent) "rb")]
      (setv mode (. (os.fstat (.fileno stream)) st_mode))
      (when (not (stat.S_ISREG mode)) (raise (ValueError "Expected regular project source.")))
      (setv data (.read stream 131073))
      (when (or (> (len data) 131072) (in b"\0" data))
        (raise (ValueError f"Expected text up to 128 KiB in {name}.")))
      [data (if (& mode stat.S_IXUSR) "100755" "100644")])))

(defclass UnknownGitRevision [ValueError])

(defn revision-id [root ref]
  (when (not (and (isinstance ref str) (re.fullmatch r"[A-Za-z0-9][A-Za-z0-9_./-]*" ref)))
    (raise (UnknownGitRevision "Choose HEAD, a Git branch, or a commit ID from (eval (revisions)).")))
  (setv result (subprocess.run ["git" "-C" root "rev-parse" "--verify" "--quiet" "--end-of-options" (+ ref "^{commit}")]
                               :capture-output True :text True))
  (when (= result.returncode 1)
    (raise (UnknownGitRevision f"Unknown Git revision '{ref}'. Use (eval (revisions)) to see available branches and commits.")))
  (when result.returncode (raise (ValueError (.strip result.stderr))))
  (.strip result.stdout))

(defn pin-work [root branch]
  "Freeze visible working source for CI without touching the operator's index or branch."
  (setv root (.resolve (Path root)) ref (+ "refs/heads/" branch "-base"))
  (when (= 0 (. (subprocess.run ["git" "-C" root "show-ref" "--verify" "--quiet" ref]) returncode))
    (return (revision-id root ref)))
  (setv base (revision-id root "HEAD") tree (snapshot root base) visible (work-files root))
  (with [tmp (TemporaryDirectory)]
    (setv env (dict os.environ :GIT_INDEX_FILE (str (/ (Path tmp) "index"))))
    (git root "read-tree" base :env env)
    (for [path (sorted (changed-files root base))]
      (cond
        (in path visible)
        (do (setv [data mode] (work-blob root path)
                  blob (.strip (.decode (subprocess.check-output ["git" "-C" root "hash-object" "-w" "--stdin"] :input data))))
            (git root "update-index" "--add" "--cacheinfo" mode blob path :env env))
        (in path (get tree :entries))
        (git root "update-index" "--force-remove" "--" path :env env)))
    (setv result (git root "write-tree" :env env))
    (if (= result (git root "rev-parse" (+ base "^{tree}"))) base
        (publish-branch root ref base result "Snapshot chat working source" "articoder@progp.test"))))

(defn page-lines [lines start count]
  (when (not (and (isinstance start Integer) (isinstance count Integer) (>= start 1) (>= count 1)))
    (raise (ValueError "Use a positive start line and line count.")))
  (.join "\n" (cut lines (- start 1) (+ start (min count 40) -1))))

(defn repo-expression [root node draft-root [coder-root None]]
  (setv [op #* args] node root (.resolve (Path root)))
  (when (= op 'revisions)
    (when args (raise (ValueError "Use (revisions).")))
    (setv head (revision-id root "HEAD")
          refs (.splitlines (git root "for-each-ref" "--sort=-committerdate" "--count=32"
                                 "--format=%(objectname) %(refname:short)" "refs/heads"))
          recent (.splitlines (git root "rev-list" "--max-count=16" head)))
    (return `(revisions (head ~head) (branches ~@(gfor row refs
               (do (setv [oid name] (.split row " " 1)) `(branch ~name ~oid)))) (history ~@recent))))
  (setv arity (if (in op '[source diff]) 3 0))
  (when (not (in (len args) [arity (+ arity 1)])) (raise (ValueError f"Wrong number of arguments for {op}.")))
  (setv view (if (> (len args) arity) (.pop args) 'working)
        live (in view '[working draft coder-draft]))
  (when (= view 'draft) (setv root (draft-root)))
  (when (= view 'coder-draft) (setv root ((or coder-root draft-root))))
  (when (not (or live (isinstance view String))) (raise (ValueError "Select working, draft, coder-draft, or a quoted revision.")))
  (setv tip (revision-id root (if live "HEAD" (str view)))
        tree (snapshot root tip)
        files (if live (work-files root) (sfor p (get tree :entries) :if (source-path? p) p))
        label (if live `(~view (base ~tip)) `(revision ~tip)))
  (when (= op 'files) (return `(files ~label ~(sorted files))))
  (defn content [path]
    (if live (.decode (get (work-blob root path) 0)) (read-file {:snapshot tree} path)))
  (when (= op 'source)
    (setv [path start count] args)
    (when (not (and (isinstance path String) (in (str path) files))) (raise (ValueError "Choose a source file from (files).")))
    (setv lines (.splitlines (content (str path))) excerpt (page-lines lines start count))
    (when (and lines (> start (len lines))) (raise (ValueError "Start line is past the end of the file.")))
    (return `(source ~path ~label ~start ~excerpt)))
  (setv parents (.split (git root "rev-list" "--parents" "-1" tip))
        before (if live tree (when (> (len parents) 1) (snapshot root (get parents 1))))
        old-files (if before (get before :entries) {})
        changes (if live (changed-files root tip)
                  (if before (git-paths root "diff" "--name-only" "--no-renames" "-z" (get before :commit) tip "--") files))
        changes (sorted (gfor p changes :if (or (in p files) (in p old-files)) p)))
  (when (= op 'changes) (return `(changes ~label ~changes)))
  (setv [path start count] args)
  (when (not (and (isinstance path String) (source-path? path) (or (in (str path) files) (in (str path) old-files))))
    (raise (ValueError "Choose a project path from (changes) or (files).")))
  (setv old (if (in (str path) old-files) (read-file {:snapshot before} (str path)) "")
        new (if (in (str path) files) (content (str path)) "")
        lines (list (difflib.unified-diff (.splitlines old :keepends True) (.splitlines new :keepends True)
                                         :fromfile (+ "a/" path) :tofile (+ "b/" path)))
        excerpt (page-lines (lfor line lines (.rstrip line "\n")) start count))
  `(diff ~path ~label ~start ~excerpt))
