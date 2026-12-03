(import json unittest)
(import pathlib [Path])
(import tempfile [TemporaryDirectory])
(import project_agent [choose-milestone])
(import project_lookup [lookup-bindings])
(import repo_files [snapshot])
(import git_publish [git])
(import test_process_lines [seed run-strategy])

(defclass ProjectLookup [unittest.TestCase]
  (defn test-planner-selects-a-path-from-either-lookup [self]
    (with [scratch (TemporaryDirectory)]
      (setv [root pin] (seed scratch) tree (snapshot root pin) path "process_fixture_value.hy")
      (.write-text (/ root path) "changed in checkout")
      (for [query ["(project-find-regexp \"defn answer\")" "(xref-find-definitions \"answer\")"]]
        (setv calls [])
        (defn provider [_ prompt]
          (setv [_ contract payload] (.split prompt "\n" 2) data (json.loads payload))
          (.append calls contract)
          (when (= (len calls) 1)
            (.assertIn self "(project-find-regexp " contract)
            (.assertIn self "(xref-find-definitions " contract)
            (return {"fixture" True "source" query}))
          (setv [[rev member line snippet]] (get data "lookup"))
          (.assertEqual self [rev member line snippet] [pin path 1 "(defn answer [] 0)"])
          (.assertNotIn self "(xref-find-definitions " contract)
          (.assertIn self "To read a lookup hit" contract)
          {"fixture" True "source" (+ "(milestone \"Change answer\" [" (json.dumps member) "] \"Done\")")})
        (setv plan (choose-milestone {:snapshot tree :invoke provider :report {"base" pin "requests" []}}
                                     {} [path]))
        (.assertEqual self (get plan "files") [path])
        (.assertEqual self (len calls) 2))))

  (defn test-lookup-scope-coordinates-and-exact-definitions [self]
    (with [scratch (TemporaryDirectory)]
      (setv [root _] (seed scratch) filename "nested dir/late.hy"
            declarations (.join "\n" (gfor n (range 27) f"(defn f{n} [] {n})")))
      (.write-text (/ root filename) (+ declarations "\n; earlier\u2028; target-here\n(defn _late [] 7)\n"))
      (.write-bytes (/ root "bad") b"target-here\x00\xff")
      (.write-text (/ root "large") (+ "target-here" (* "x" 131072)))
      (git root "add" "--" filename "bad" "large")
      (git root "-c" "user.name=Test" "-c" "user.email=fixture@test" "commit" "-qm" "Index fixture")
      (setv tree (snapshot root) pin (get tree :commit)
            caps (lookup-bindings {:snapshot tree} [filename "bad" "large"])
            search (get caps "project-find-regexp") defs (get caps "xref-find-definitions")
            excerpt (get caps "source"))
      (.assertEqual self (search "target-here") [[pin filename 29 "; target-here"]])
      (.assertEqual self (defs "_late") [[pin filename 30 "(defn _late [] 7)"]])
      (.assertEqual self (excerpt (get (defs "_late") 0) 1) "(defn _late [] 7)")
      (.assertEqual self (defs "answer") [])
      (.assertEqual self (search "^absent$") [])
      (with [(.assertRaises self ValueError)] (search "["))
      (for [location [["HEAD" filename 1 ""] [pin "README.md" 1 ""] [pin filename 999 ""]]]
        (with [(.assertRaises self ValueError)] (excerpt location)))))

  (defn test-checked-project-strategy-composes-lookups-with-source [self]
    (with [scratch (TemporaryDirectory)]
      (setv [root pin] (seed scratch)
            stage "(if (= (source (car (xref-find-definitions \"answer\")) 1) (source (car (project-find-regexp \"^[(]defn answer\")) 1)) (baseline! files) \"wrong location\")"
            report (run-strategy scratch root pin stage))
      (.assertEqual self (get report "status") "passed" (str report)))))
