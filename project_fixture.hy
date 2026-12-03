(import agent_forms [source-of])
(import json)

(defn check-fixture [checkout modules]
  "Run real unittest cases in the enclosing sandbox. Inject only for trusted test fixtures."
  (import subprocess sysconfig)
  (import pathlib [Path])
  (import project_ci [runner])
  (setv python (/ (Path (sysconfig.get-path "scripts")) "python3")
        child (subprocess.run
          [python "-B" "-c" "import sys, hy; hy.eval(hy.read(sys.argv.pop(1)), globals())"
           runner #* modules]
          :cwd checkout :stdout subprocess.PIPE :stderr subprocess.STDOUT
          :encoding "utf-8" :errors "replace" :timeout 30)
        [log marker payload] (.rpartition child.stdout "\nARTICODER-RESULT "))
  (when (or (not marker) (not (in child.returncode [0 1])))
    (return {"tests" 0 "passed" False "failed" False "log" child.stdout}))
  (setv summary (json.loads (get (.split payload "\n" 1) 0)))
  (.pop summary "_empty" None)
  (| summary {"log" log}))

(setv claim "Find the nearest common ancestor of two stored revisions."
      next-goal "Expose the shared ancestor through the revision inspection language."
      sample-test "(import unittest)
(import releases [open-store intern-revision!])

(defclass SharedAncestor [unittest.TestCase]
  (defn test-forks [self]
    (import releases)
    (.assertTrue self (hasattr releases \"common_ancestor\"))
    (setv store (open-store \":memory:\"))
    (.addCleanup self store.close)
    (defn branch [source parent] (intern-revision! store \"sample\" [] source parent))
    (setv root (branch \"a\" None) fork (branch \"b\" root)
          left (branch \"c\" fork) right (branch \"d\" fork))
    (.assertEqual self fork (releases.common-ancestor store left right))
    (.assertEqual self left (releases.common-ancestor store left left))
    (.assertIsNone self (releases.common-ancestor store right (branch \"e\" None)))))
"
      anchor "(defn evidence [store ident]"
      implementation "(defn common-ancestor [store left right]
  (setv ancestors (set (lineage store right)))
  (next (gfor ident (lineage store left) :if (in ident ancestors) ident) None))

")

(defn recorded-turn [stage replies [contract "Return the stage reply."] [context None]]
  "Run one real project turn with scripted replies and return [answer prompts]."
  (import project_agent [ask])
  (setv script (iter replies) prompts [])
  (defn backend [_ prompt]
    (setv reply (try (next script)
                  (except [StopIteration]
                    (raise (ValueError f"Recorded {stage} turn exhausted its reply script after {(len prompts)} replies.") :from None))))
    (.append prompts prompt)
    {"fixture" True "source" (if (is (type reply) str) reply (source-of reply))})
  [(ask {:invoke backend :report {"requests" []}} stage contract (or context {}))
   prompts])

(defn replay [plan test edit review]
  (defn reply [policy prompt]
    (setv contract (get (.splitlines prompt) 1))
    (when (.startswith contract "Large context.")
      (setv proposed (json.loads (get (.split prompt "\n" 2) 2)))
      (return {"fixture" True "source" (source-of (hy.as-model `(confirm ~(get proposed "ref"))))}))
    (for [[prefix form] [["Return (milestone" plan] ["Return (acceptance" test]
                         ["Return (edits" edit] ["Apply GUIDELINES.md" review]]]
      (when (.startswith contract prefix)
        (return {"fixture" True "source" (source-of form)})))
    (raise (ValueError "Unexpected fixture stage.")))
  reply)

(setv fixture (replay
  `(milestone ~claim ["releases.hy"] ~next-goal)
  `(acceptance "test_shared_ancestor.hy" ~sample-test)
  `(edits (replace "releases.hy" ~anchor ~(+ implementation anchor)))
  '(review "Reusing lineage keeps the fork-point rule visible in one expression." 8)))

(setv coder-test "(import unittest)
(import coder [coder])
(import programs [repository clamp-goal])

(defclass RepairEvidence [unittest.TestCase]
  (defn test-retry-with-all-failures [self]
    (setv prompts [] replies (iter [\"(max lower value)\" \"(min upper (max lower value))\"]))
    (defn propose [prompt] (.append prompts prompt) (next replies))
    (setv repo (coder (repository propose clamp-goal) clamp-goal))
    (.assertEqual self (get repo :failures) [])
    (.assertEqual self (len prompts) 2)
    (.assertIn self \"clamp(9, 0, 5)\" (get prompts 0))
    (.assertNotIn self \"clamp(8, 4, 4)\" (get prompts 0))
    (for [failure [\"clamp(9, 0, 5)\" \"clamp(8, 4, 4)\"]]
      (.assertIn self failure (get prompts 1)))))
"
      coder-fixture (replay
        '(milestone "Start repairs with one counterexample and send the full diagnosis on retry."
                    ["coder.arti" "agent_forms.hy" "programs.hy"]
                    "Let a coder request the previous attempt's source as evidence when repairing a retry.")
        `(acceptance "test_coder_retry.hy" ~coder-test)
        '(edits (replace "coder.arti" "  (until" "  (unless (satisfies? repo goal)
    (revise! repo goal (first-failure repo)))
  (until"))
        '(review "The first-failure clause shortens the first prompt while the existing loop still explains every failing case on retry." 8)))

(defn mail-fixture [policy prompt]
  (import hy json)
  (import turn_forms [turn-field])
  (if (.startswith prompt "(turn ")
      (setv turn (hy.read prompt) stage (str (get turn 1)) inbox (turn-field turn 'notices)
            [facts] (turn-field turn 'evidence) evidence (dfor [k v] (.items facts) (str k) v))
      ;; An interrupted pre-declaration fixture run keeps its original input.
      (do (setv [_ instruction notices encoded] (.splitlines prompt)
                inbox (cut (hy.read notices) 1 None) evidence (json.loads encoded)
                stage (get {"Ask" "request" "Answer" "reply" "Read" "acknowledge"}
                           (get (.split instruction) 0)))))
  (setv form (cond
    (= stage "request")
      `(send! (topic "patches@progp.test" review)
              (quote (review-request ~(hy.read (get evidence "artifact")) "Which case proves the change?")))
    (= stage "reply")
      `(send! ~(get inbox 0 3) (quote (review "The frozen acceptance case exercises the change." 8))
              :in-reply-to ~(get inbox 0 1))
    (= stage "acknowledge")
      `(acknowledge ~(get inbox 0 1) ~(get inbox 0 -1 2) "Keep the frozen acceptance case.")
    True (raise (ValueError "Unexpected mail stage."))))
  {"fixture" True "source" (source-of form)})
