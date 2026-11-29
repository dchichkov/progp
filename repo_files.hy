(import os subprocess)
(import tempfile [TemporaryDirectory])
(import pathlib [Path])

(setv project-root (. (.resolve (Path __file__)) parent))

(defn snapshot [root [ref "HEAD"]]
  (setv root (.resolve (Path root)))
  (defn git-bytes [#* args]
    (subprocess.check-output ["git" "-C" (str root) #* args] :stderr subprocess.PIPE))
  (setv commit (.strip (.decode (git-bytes "rev-parse" "--verify" "--end-of-options" (+ ref "^{commit}"))))
        entries {})
  (for [record (filter None (.split (git-bytes "ls-tree" "-rz" commit) b"\x00"))]
    (setv [meta path] (.split record b"\t" 1) [mode kind oid] (.split meta))
    (when (in mode [b"100644" b"100755"])
      (setv (get entries (.decode path "utf-8" "surrogateescape")) (.decode oid))))
  {:root root :commit commit :entries entries})

(defclass PinnedDocumentPath [str]
  "A path explicitly selected by the host for document reading.")

(defn read-file [repo path]
  (setv tree (.get repo ':snapshot))
  (when (not tree) (raise (ValueError "No Git snapshot is attached to this repository.")))
  (setv oid (.get (get tree :entries) path))
  (when (not oid) (raise (ValueError f"No tracked regular file at {(repr path)} in the pinned tree.")))
  (setv git ["git" "-C" (str (get tree :root)) "cat-file"])
  (setv [max-bytes limit-label] (if (isinstance path PinnedDocumentPath)
    [1048576 "1 MiB"] [131072 "128 KiB"]))
  (when (> (int (subprocess.check-output [#* git "-s" oid])) max-bytes)
    (raise (ValueError f"File exceeds the {limit-label} text limit: {path}")))
  (setv data (subprocess.check-output [#* git "blob" oid]))
  (when (in b"\x00" data) (raise (ValueError f"Expected a text file: {path}")))
  (.decode data "utf-8"))

(defn staged-paths [root base [env None]]
  (setv names (subprocess.check-output
    ["git" "-C" (str root) "diff" "--cached" "--no-renames" "--name-only" "-z" base "--"] :env env))
  (lfor name (.split names b"\x00") :if name (.decode name "utf-8" "surrogateescape")))

(defn changed-paths [root base patch [commit None]]
  "Compare the verified patch's actual trees, including both sides of moves."
  (with [directory (TemporaryDirectory)]
    (setv env (dict os.environ :GIT_INDEX_FILE (str (/ (Path directory) "index"))))
    (defn git [args [data None]]
      (subprocess.check-output ["git" "-C" (str root) #* args] :input data :env env :stderr subprocess.PIPE))
    (git ["read-tree" base])
    (git ["apply" "--cached" "--whitespace=nowarn" "-"] patch)
    (when commit (git ["diff" "--cached" "--quiet" commit "--"]))
    (staged-paths root base env)))
