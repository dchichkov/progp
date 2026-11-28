(import subprocess)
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

(defn read-file [repo path]
  (setv tree (.get repo ':snapshot))
  (when (not tree) (raise (ValueError "No Git snapshot is attached to this repository.")))
  (setv oid (.get (get tree :entries) path))
  (when (not oid) (raise (ValueError f"No tracked regular file at {(repr path)} in the pinned tree.")))
  (setv git ["git" "-C" (str (get tree :root)) "cat-file"])
  (when (> (int (subprocess.check-output [#* git "-s" oid])) 131072)
    (raise (ValueError f"File exceeds the 128 KiB text limit: {path}")))
  (setv data (subprocess.check-output [#* git "blob" oid]))
  (when (in b"\x00" data) (raise (ValueError f"Expected a text file: {path}")))
  (.decode data "utf-8"))
