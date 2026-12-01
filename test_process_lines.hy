(import unittest)
(import importlib [import-module])
(import importlib.util [find-spec])
(import collections.abc [Mapping])
(import json)
(import pathlib [Path])
(import tempfile [TemporaryDirectory])
(import types [SimpleNamespace])
(import unittest.mock [patch])
(import git_publish [git])
(import prog_eval [compile-prog read-prog])
(import project_agent [experiment strategy-route])
(import project_fixture [check-fixture replay])

(defn seed [scratch]
  (setv root (/ (Path scratch) "repo"))
  (.mkdir root)
  (git root "init" "-q")
  (.write-text (/ root "README.md") "Process capability fixture.")
  (.write-text (/ root "process_fixture_value.hy") "(defn answer [] 0)\n")
  (.write-text (/ root "test_fixture_base.hy")
    "(import unittest)\n(import process_fixture_value [answer])\n(defclass BaseTest [unittest.TestCase]\n  (defn test-answer-is-an-integer [self] (.assertIsInstance self (answer) int)))\n")
  (.mkdir (/ root "nested dir"))
  (for [path ["fixture-shared.arti" "nested dir/shared form.arti" "nested dir/pinned only.arti"]]
    (.write-text (/ root path) "(defprog example [] 1)\n"))
  (git root "add" ".")
  (git root "-c" "user.name=Test" "-c" "user.email=test@example.test" "commit" "-qm" "Pinned tree")
  (setv pin (.strip (git root "rev-parse" "HEAD")))
  (git root "rm" "-q" "--" "nested dir/pinned only.arti")
  (git root "-c" "user.name=Test" "-c" "user.email=test@example.test" "commit" "-qm" "Remove pinned-only path")
  (.write-text (/ root "untracked form.arti") "(defprog untracked [] 1)\n")
  [root pin])

(defn checked [caps body]
  ((compile-prog (read-prog (+ "(defprog count-forms [] " body ")")) caps)))

(defn process-form [#* argv]
  (+ "(process-lines " (.join " " (map json.dumps argv)) ")"))

(defn run-strategy [scratch root pin first-stage]
  (setv invoke (replay
    '(milestone "Make the fixture answer one." ["process_fixture_value.hy"] "Done.")
    '(acceptance "test_fixture_answer.hy" "(import unittest)\n(import process_fixture_value [answer])\n(defclass AnswerTest [unittest.TestCase]\n  (defn test-answer [self] (.assertEqual self (answer) 1)))\n")
    '(edits (replace "process_fixture_value.hy" "[] 0" "[] 1"))
    '(review "The fixture test verifies that answer returns one." 8))
    source (+ "(defprog develop [files] " first-stage " (select!) (prove-gap!) (verified-patch!))")
    token (.set strategy-route (fn [] (SimpleNamespace :id "process-fixture" :source source))))
  (try
    (with [_ (patch "project_agent.check_project" :side-effect check-fixture)]
      (experiment root pin ["README.md"] "Make the fixture answer one." invoke (/ (Path scratch) "run")))
    (finally (.reset strategy-route token))))

(defclass FixturePreflight [unittest.TestCase]
  (defn test-pinned-strategy-fixture [self]
    (with [scratch (TemporaryDirectory)]
      (setv [root pin] (seed scratch))
      (.assertTrue self (checked {"file-present" (fn [path] (.is-file (/ root path)))}
        "(file-present \"untracked form.arti\")"))
      (.assertEqual self (.splitlines (git root "ls-files" "--" "*.arti"))
        ["fixture-shared.arti" "nested dir/shared form.arti"])
      (.assertEqual self (.strip (git root "ls-tree" "--name-only" pin "--" "nested dir/pinned only.arti"))
        "nested dir/pinned only.arti")
      (setv report (run-strategy scratch root pin "(baseline! files)"))
      (.assertEqual self (.get report "status") "passed" (str report)))))

(defclass ProcessLinesTest [unittest.TestCase]
  (defn test-git-prefers-homebrew-with-system-fallback [self]
    (setv executable (getattr (import-module "process_lines") "_git_executable"))
    (with [_ (patch "process_lines.os.access" :return-value True)]
      (.assertEqual self (executable) "/opt/homebrew/opt/git/bin/git"))
    (with [_ (patch "process_lines.os.access" :return-value False)]
      (.assertEqual self (executable) "/usr/bin/git")))

  (defn test-checked-printf-repeated-line-format [self]
    (setv factory (getattr (import-module "process_lines") "process_bindings")
          escaped (+ "%s" (chr 92) "n")
          newline (+ "%s" (chr 10)))
    (with [scratch (TemporaryDirectory)]
      (setv caps (factory scratch))
      (for [format [(+ escaped escaped) (+ newline newline) (+ escaped newline)]]
        (.assertEqual self (checked caps (process-form "printf" format "" "has spaces"))
          ["" "has spaces"]))
      (for [format [(+ escaped "%d" (chr 10)) (+ newline "tail")]]
        (with [(.assertRaises self ValueError)]
          (checked caps (process-form "printf" format "one" "2"))))))

  (defn test-checked-process-bindings-and-pinned-strategy [self]
    (.assertIsNotNone self (find-spec "process_lines") "Missing process_lines module")
    (setv factory (getattr (import-module "process_lines") "process_bindings" None))
    (.assertTrue self (callable factory) "Missing process-bindings factory")
    (with [scratch (TemporaryDirectory)]
      (setv [root pin] (seed scratch)
            caps (factory root)
            listing (process-form "git" "ls-files" "*.arti")
            punctuation "literal $HOME; | & * # \"quotes\"")
      (.assertIsInstance self caps Mapping)
      (.assertTrue self (callable (.get caps "process-lines")))
      (.assertEqual self (checked caps listing) ["fixture-shared.arti" "nested dir/shared form.arti"])
      (for [[alias canonical nonempty empty] [["len" "length" 2 0]
                                            ["count" "length" 2 0]
                                            ["first" "car" "fixture-shared.arti" None]]]
        (.assertIs self (.get caps alias) (get caps canonical))
        (for [name [alias canonical]]
          (.assertEqual self (checked caps f"({name} {listing})") nonempty)
          (.assertEqual self (checked caps f"({name} [])") empty)))
      (.assertEqual self (checked caps (process-form "git" "ls-files" "--" "nested dir/shared form.arti"))
        ["nested dir/shared form.arti"])
      (.assertEqual self (checked caps (process-form "git" "ls-files" "untracked form.arti")) [])
      (for [ending [(+ (chr 92) "n") (chr 10)]]
        (setv printing (process-form "printf" (+ "%s" ending) punctuation "" "-n" ""))
        (.assertEqual self (checked caps printing) [punctuation "" "-n" ""])
        (.assertEqual self (checked caps (+ "(car " printing ")")) punctuation))
      (for [argv [["echo" "outside the grant"] ["git" "status"]
                  ["git" "ls-files" "--cached"] ["printf" "%d" "7"]]]
        (with [(.assertRaises self #(ValueError PermissionError RuntimeError))]
          (checked caps (process-form #* argv))))
      (setv first-stage (+ "(if (length " listing ") (if (car "
        (process-form "git" "ls-files" "--" "nested dir/pinned only.arti")
        ") (baseline! files) \"not the pinned checkout\") \"no tracked forms\")")
        report (run-strategy scratch root pin first-stage))
      (.assertEqual self (.get report "status") "passed" (str report)))))
