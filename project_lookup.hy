"Read-only project navigation over an authorized set of paths in a Git snapshot."
(import subprocess)
(import coder_context [definition-locations diagnostic-frames])
(import repo_files [read-file])
(import run_budget [time-limit])

(setv lookup-forms '((project-find-regexp "pattern") (xref-find-definitions "identifier")))

(defn lookup-bindings [run files [documents None]]
  (setv tree (get run :snapshot) pin (get tree :commit)
        allowed (.intersection (set files) (get tree :entries))
        documents (dfor [name body] (.items (or documents {})) :if (in name allowed) name body)
        git ["git" "-C" (str (get tree :root)) "--literal-pathspecs" "grep" "--no-color" "--no-textconv" "-I"])

  (defn read [path]
    (if (in path documents) (get documents path) (read-file run path)))

  (defn grep [args]
    (try (setv result (subprocess.run [#* git #* args] :capture-output True :timeout (time-limit)))
         (except [error subprocess.TimeoutExpired]
           (raise (ValueError "Run wall-clock budget exhausted during source lookup.") :from error)))
    (when (not (in result.returncode [0 1]))
      (raise (ValueError (.strip (.decode (cut result.stderr 0 512) "utf-8" "replace")))))
    result.stdout)

  (defn candidates [args definitions]
    (setv paths (sorted (gfor path allowed
                         :if (or (not definitions) (.endswith path #(".hy" ".arti" ".py" ".pyi" ".pyw")))
                         path)))
    (for [start (range 0 (len paths) 64)]
      (setv names (grep ["-l" "-z" #* args #* (cut paths start (+ start 64))]))
      (for [entry (filter None (.split names b"\x00"))]
        (yield (.removeprefix (.decode entry "utf-8" "surrogateescape") (+ pin ":"))))))

  (defn first-match [args path body]
    (setv result (grep ["-h" "-n" "--column" "-m" "1" #* args path])
          [row column _] (.split result b":" 2)
          physical (.split (.encode body) b"\n" (int row))
          before (.join b"\n" [#* (cut physical 0 (- (int row) 1))
                                 (cut (get physical (- (int row) 1)) 0 (- (int column) 1))]))
    ;; Git reports LF rows and byte columns. Source excerpts count splitlines().
    (len (.splitlines (+ (.decode before "utf-8" "ignore") "x"))))

  (defn lookup [definitions query]
    (when (not (and (isinstance query str) (<= 1 (len query) 512)
                    (not (in "\x00" query)) (not (in "\n" query))))
      (raise (ValueError "Use one nonempty search line of at most 512 characters.")))
    (setv args [(if definitions "-F" "-E") "-e" query pin "--"]
          hits [])
    (for [path (candidates args definitions)]
      ;; Git can match binary-looking, oversized or non-UTF-8 blobs. Apply the usual text grant.
      (try (setv body (read path))
           (except [ValueError] (continue)))
      (setv lines (.splitlines body))
      (when (not lines) (continue))
      (setv numbers (if definitions
                     (lfor [name line] (definition-locations path body query) line)
                     [(min (len lines) (first-match args path body))]))
      (for [line numbers]
        (.append hits [pin path line (cut (get lines (- line 1)) 0 180)])
        (when (= (len hits) 24) (return hits))))
    hits)

  (| (navigation-bindings pin documents allowed read (.get run ':checkout))
     {"project-find-regexp" (fn [pattern] (lookup False pattern))
      "xref-find-definitions" (fn [name] (lookup True name))}))

(defn navigation-bindings [pin documents allowed read checkout]
  (defn document [path]
    (when (not (and (isinstance path str) (in path documents)))
      (raise (ValueError "Expected a document pinned to this request.")))
    path)

  (defn occur [pattern path]
    (setv body (get documents (document path)))
    (when (not (and (isinstance pattern str) (<= 1 (len pattern) 512)
                    (not (in "\x00" pattern)) (not (in "\n" pattern))))
      (raise (ValueError "Expected a single-line document regexp of 1–512 characters.")))
    ;; Normalize to the same one-based lines used by source and context-read.
    (setv lines (.splitlines body)
          result (subprocess.run ["/usr/bin/grep" "-inE" "-m" "24" "-e" pattern]
                   :input (.encode (if lines (+ (.join "\n" lines) "\n") "")) :capture-output True :timeout (time-limit)))
    (when (not (in result.returncode [0 1]))
      (raise (ValueError (.strip (.decode result.stderr "utf-8" "replace")))))
    (setv matches [])
    (for [row (.splitlines (.decode result.stdout))]
      (setv line (int (get (.split row ":" 1) 0)))
      (.append matches [pin path line (cut (get lines (- line 1)) 0 180)]))
    matches)

  (defn next-error [result [index 0]]
    (when (not (and (is (type index) int) (<= 0 index 31)))
      (raise (ValueError "Expected a traceback frame index from 0 to 31.")))
    (setv log (if (isinstance result dict) (.get result "log") result))
    (when (not (isinstance log str)) (raise (ValueError "Expected a diagnostic or CI result.")))
    (for [[path line] (diagnostic-frames log checkout) :if (in path allowed)]
      (try (setv lines (.splitlines (read path)))
           (except [ValueError] (continue)))
      (when (<= 1 line (len lines))
        (when (= index 0) (return [pin path line (cut (get lines (- line 1)) 0 180)]))
        (-= index 1)))
    None)

  (defn source [location [count 20]]
    (when (not (and (isinstance location list) (= (len location) 4)
                    (= (get location 0) pin) (isinstance (get location 1) str)
                    (in (get location 1) allowed) (is (type (get location 2)) int)
                    (is (type count) int) (<= 1 count 80)))
      (raise (ValueError "Expected a location in this snapshot and a count of 1–80 lines.")))
    (setv start (- (get location 2) 1) lines (.splitlines (read (get location 1))))
    (when (not (<= 0 start (- (len lines) 1))) (raise (ValueError "Invalid source line.")))
    (.join "\n" (cut lines start (+ start count))))

  {"source" source "document" document "occur" occur "next-error" next-error})

(defn navigation-read [run view form]
  "Evaluate a read expression using only text already pinned to this turn."
  (import json)
  (import prog_eval [compile-prog])
  (import hy.models [Expression Integer List String Symbol])
  (import agent_forms [source-of])
  (setv fields (dfor f view.fields :if (in f.name ["documents" "sources" "milestone" "failure" "test_error" "witness_retry" "previous_attempts"])
                  f.name (json.loads f.original))
        docs (.get fields "documents" {}) sources (.get fields "sources" {})
        paths (set (.get (or (.get fields "milestone") {}) "files" sources))
        texts (| (dfor [k v] (.items sources) :if (in k paths) k v) docs)
        latest (next (reversed (.get fields "previous_attempts" [])) {})
        result (or (.get latest "regressions") (.get latest "acceptance") {})
        failure (or (.get (.get fields "witness_retry" {}) "test_error")
                    (when (not (.get result "passed")) (.get result "log"))
                    (.get fields "test_error") (.get fields "failure"))
        caps (navigation-bindings (.get (get run :report) "base") docs texts texts.__getitem__ (.get run ':checkout)))
  (setv (get caps "car") (fn [items] (when items (get items 0))))
  (when (is-not failure None) (setv (get caps "failure") failure))
  ;; Admit only bounded navigation calls and literal coordinates at the model boundary.
  (defn check [node]
    (cond
      (isinstance node Expression)
      (do
        (when (not (and node (isinstance (get node 0) Symbol)
                        (callable (.get caps (str (get node 0))))))
          (raise (ValueError "Expected a pinned navigation form.")))
        (for [arg (cut node 1 None)] (check arg)))
      (isinstance node List) (for [arg node] (check arg))
      (not (or (isinstance node #(String Integer)) (= node 'failure)))
      (raise (ValueError "Expected a navigation argument."))))
  (check form)
  (try
    (setv value ((compile-prog `(defprog read-location [] ~form) caps :fuel 64)))
    (except [error [IndexError TypeError KeyError]]
      (raise (ValueError "Invalid arguments to the navigation form.") :from error)))
  (setv clipped (and (isinstance value str) (> (len value) 8192)))
  {"query" (source-of form) "value" (if clipped (cut value 0 8192) value) "clipped" clipped})
