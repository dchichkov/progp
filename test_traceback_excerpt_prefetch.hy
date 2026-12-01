(import inspect json traceback unittest hy)
(import project_agent [ask])

(setv member "pkg/widget.py"
      unselected "other/widget.py"
      broken-line "    assert False, 'label must be ready'  # pinned-violet-marker"
      padding (lfor n (range 800) (+ "    # " (str n) " " (* "padding for source compaction " 4)))
      source-lines (+ ["def label():"] padding [broken-line "    # Keep the ready label stable."] padding ["    return 'ready'"])
      pinned-source (.join "\n" source-lines)
      target (+ 2 (len padding))
      reply (.format "(edits (replace {} {} {}))" (json.dumps member) (json.dumps broken-line) (json.dumps "    # The ready label is unconditional."))
      excerpt-keys ["field" "member" "start" "total_lines" "text"])

(defn failure-at [path]
  (setv namespace {})
  (exec (compile pinned-source path "exec") namespace)
  (try
    ((get namespace "label"))
    (except [AssertionError] (traceback.format-exc))))

(defn recorded-edit [case failure [read-start None] [options None]]
  (setv prompts [])
  (defn invoke [_ prompt]
    (.append prompts prompt)
    {"source" (if (and (is-not read-start None) (= (len prompts) 1))
                   (.format "(context-read \"sources\" {} {} 3)" (json.dumps member) read-start)
                   reply)
     "fixture" True})
  (try
    (setv answer (ask {:invoke invoke :report {"requests" []}
                       :context-tokens 12000 :confirm-tokens 100000}
                      "edit" "Return the file edit as (edits (replace path old new))."
                      {"goal" "Keep the ready label stable."
                       "milestone" {"claim" "Return the ready label." "files" [member] "needs_edit" [member]}
                       "sources" {member pinned-source}
                       "failure" failure}
                      #** (or options {}))
          bodies (lfor prompt prompts (json.loads (get (.split prompt "\n" 2) 2))))
    (except [error Exception]
      (.fail case (.format "Recorded edit conversation failed after {} provider calls: {}" (len prompts) error))))
  (.assertEqual case answer (hy.read reply))
  [prompts bodies])

(defn source-excerpts [body]
  (setv records [])
  (defn visit [value]
    (cond
      (isinstance value dict)
        (if (and (= (.get value "field") "sources") (all (gfor key excerpt-keys (in key value))))
            (.append records (dfor key excerpt-keys key (get value key)))
            (for [child (.values value)] (visit child)))
      (isinstance value list)
        (for [child value] (visit child))))
  (visit body)
  records)

(defn pinned-excerpt [start count]
  {"field" "sources" "member" member "start" start "total_lines" (len source-lines)
   "text" (.join "\n" (cut source-lines (- start 1) (+ (- start 1) count)))})

(defn verify-first-prompt [case body failure]
  (.assertEqual case (.get body "failure") failure)
  (.assertIn case "sources" body)
  (.assertIn case member (get body "sources"))
  (.assertNotIn case "pinned-violet-marker" (json.dumps (get body "sources")))
  (.assertIn case ":excerpts 4" (.get body "read_allowance" "")))

(defclass FixturePreflight [unittest.TestCase]
  (defn test_compacted_edit_can_still_read_pinned_source [self]
    (setv failure (failure-at member))
    (.assertIn self (.format "File \"{}\", line {}, in label" member target) failure)
    ;; Read away from the traceback so this uses the existing interactive contract only.
    (setv [prompts bodies] (recorded-edit self failure 20))
    (.assertEqual self (len prompts) 2)
    (verify-first-prompt self (get bodies 0) failure)
    (.assertIn self (pinned-excerpt 20 3) (source-excerpts (get bodies 1)))))

(defclass TracebackExcerptPrefetch [unittest.TestCase]
  (defn test_selected_traceback_saves_one_provider_call [self]
    (setv failure (failure-at member)
          [prompts bodies] (recorded-edit self failure))
    (.assertEqual self (len prompts) 1)
    (verify-first-prompt self (get bodies 0) failure)
    (setv excerpts (source-excerpts (get bodies 0)))
    (.assertEqual self (len excerpts) 1 "The first compacted edit prompt should carry one pinned traceback excerpt.")
    (setv excerpt (get excerpts 0)
          start (get excerpt "start")
          count (len (.splitlines (get excerpt "text"))))
    (.assertTrue self (<= 1 count 80))
    (.assertTrue self (<= 1 start target (+ start count -1)))
    (.assertEqual self excerpt (pinned-excerpt start count))
    (.assertIn self "prefetch_traceback" (. (inspect.signature ask) parameters))
    (setv control-start (- target 1)
          [control-prompts control-bodies] (recorded-edit self failure control-start {"prefetch_traceback" False}))
    (.assertEqual self (len control-prompts) 2)
    (verify-first-prompt self (get control-bodies 0) failure)
    (.assertEqual self (source-excerpts (get control-bodies 0)) [])
    (.assertIn self (pinned-excerpt control-start 3) (source-excerpts (get control-bodies 1)))
    (print (.format "Provider calls: selector={}, control={}" (len prompts) (len control-prompts)))
    (print (.format "Rendered UTF-8 bytes across calls: selector={}, control={}" (sum (gfor p prompts (len (.encode p "utf-8")))) (sum (gfor p control-prompts (len (.encode p "utf-8")))))))

  (defn test_unselected_traceback_does_not_prefetch [self]
    (setv failure (failure-at unselected)
          [prompts bodies] (recorded-edit self failure))
    (.assertEqual self (len prompts) 1)
    (verify-first-prompt self (get bodies 0) failure)
    (.assertEqual self (source-excerpts (get bodies 0)) [])))
