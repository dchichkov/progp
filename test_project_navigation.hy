(import json unittest)
(import tempfile [TemporaryDirectory])
(import pathlib [Path])
(import project_fixture [recorded-turn])
(import project_lookup [lookup-bindings])
(import repo_files [snapshot])
(import git_publish [git])
(import test_process_lines [seed run-strategy])
(import project_help [help-bindings])
(import project_agent [ask])

(defn last-read [prompts]
  (get (json.loads (get (.split (get prompts -1) "\n" 2) 2)) "requested_excerpt" "value"))

(defclass ProjectNavigation [unittest.TestCase]
  (defn test-granted-large-document-is-searchable-in-both-interfaces [self]
    (setv path "FEEDBACK.md" body (+ (* "old paragraph\n" 11000) "## Prefix caching\nUse the pinned request.\n")
          context {"documents" {path body}}
          pos '(car (occur "prefix caching" (document "FEEDBACK.md")))
          [answer prompts] (recorded-turn "plan" [`(source ~pos 2) '(done)] "Return (done)." context))
    (.assertEqual self answer '(done))
    (.assertEqual self (last-read prompts) "## Prefix caching\nUse the pinned request.")
    (with [tmp (TemporaryDirectory)]
      (setv root (Path tmp))
      (git root "init" "-q")
      (.write-text (/ root path) body)
      (git root "add" path)
      (git root "-c" "user.name=Test" "-c" "user.email=test@test" "commit" "-qm" "Pin document")
      (setv tree (snapshot root) run {:snapshot tree} caps (lookup-bindings run [path] {path body})
            loc (get ((get caps "project-find-regexp") "Prefix caching") 0))
      (.assertEqual self loc [(get tree :commit) path 11001 "## Prefix caching"])
      (.assertEqual self ((get caps "occur") "PREFIX caching" ((get caps "document") path)) [loc])
      (.assertEqual self ((get caps "source") loc 1) "## Prefix caching")
      (.assertEqual self ((get (lookup-bindings run [path]) "project-find-regexp") "Prefix caching") [])
      (with [(.assertRaises self ValueError)] ((get caps "occur") "." "OTHER.md"))))

  (defn test-navigate-selected-error-frames [self]
    (setv log (+ "  File \"good.hy\", line 1, in outer\n"
                 "  File \"good.hy\", line 2, in inner\n"
                 "  File \"other.hy\", line 1, in outside\n")
          ctx {"sources" {"good.hy" "outer\ninner" "other.hy" "outside"}
               "milestone" {"files" ["good.hy"]} "failure" log}
          replies ['(source (next-error failure) 1) '(next-error failure 1) '(next-error failure 2) '(done)]
          [answer prompts] (recorded-turn "edit" replies "Return (done)." ctx))
    (.assertEqual self (last-read (cut prompts 0 2)) "inner")
    (.assertEqual self (last-read (cut prompts 0 3)) [None "good.hy" 1 "outer"])
    (.assertIsNone self (last-read prompts)))

  (defn test-next-error-follows-the-latest-failed-check [self]
    (setv context {"sources" {"code.hy" "before\nafter"}
                   "failure" "  File \"code.hy\", line 1, in baseline"
                   "previous_attempts" [{"acceptance" {"passed" True "log" "OK"}
                                         "regressions" {"passed" False "log" "  File \"code.hy\", line 2, in retry"}}]}
          [_ prompts] (recorded-turn "edit" ['(source (next-error failure) 1) '(done)] "Return (done)." context))
    (.assertEqual self (last-read prompts) "after"))

  (defn test-checked-strategy-uses-its-effective-help-and-read-grants [self]
    (with [tmp (TemporaryDirectory)]
      (setv [root pin] (seed tmp)
            stage "(if (contains? (apropos \"review\") \"obtain-review!\") (if (describe-function \"obtain-review!\") (if (source (car (occur \"fixture\" (document \"README.md\"))) 1) (baseline! files) 0) 0) 0)"
            report (run-strategy tmp root pin stage))
      (.assertEqual self (get report "status") "passed" (.get report "error"))))

  (defn test-callable-help-is-filtered-and-composable-on-a-turn [self]
    (setv grants {"review!" (fn [patch] patch) "review-data" "private"}
          helpers (help-bindings grants) prompts [] replies (iter ["(apropos \"REVIEW\")"
                   "(describe-function \"review!\")" "(done)"]))
    (defn provider [_ prompt]
      (.append prompts (json.loads (get (.split prompt "\n" 2) 2)))
      {"fixture" True "source" (next replies)})
    (.assertEqual self (ask {:invoke provider :report {"requests" []} :callable-help helpers}
                            "edit" "Return (done)." {}) '(done))
    (.assertEqual self (get prompts 1 "apropos") ["review!"])
    (.assertEqual self (get prompts 2 "describe-function")
      {"name" "review!" "arguments" ["patch"] "example" "(review! patch)"})
    (with [(.assertRaises self ValueError)] ((get helpers "describe-function") "review-data"))))
