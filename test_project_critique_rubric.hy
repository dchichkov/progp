(import hy json unittest)
(import pathlib [Path])
(import tempfile [TemporaryDirectory])
(import project_agent)

(setv custom-guidelines "For this project, explain whether the changed label makes its state clearer.\n"
      observation "The label in label.hy changes from draft to ready."
      sample-patch "diff --git a/label.hy b/label.hy\n--- a/label.hy\n+++ b/label.hy\n@@ -1 +1 @@\n-(setv label \"draft\")\n+(setv label \"ready\")\n")

(defn review-body [case arguments]
  (for [arg arguments :if (isinstance arg str)]
    (for [[index char] (enumerate arg) :if (= char "{")]
      (setv body (try (json.loads (cut arg index None))
                     (except [json.JSONDecodeError] None)))
      (when (and (isinstance body dict) (in "guidelines" body))
        (return body))))
  (.fail case "The review prompt must include a JSON body after the text protocol."))

(defn review-legacy-project [case]
  (setv calls [])
  (defn invoke [#* args #** kwargs]
    (.append calls (+ (list args) (list (.values kwargs))))
    {"source" (+ "(review " (json.dumps observation) " 8)") "subscription" True})
  (with [scratch (TemporaryDirectory)]
    (setv root (Path scratch)
          guidelines-file (/ root "GUIDELINES.md")
          plan {"claim" "Use ready for the completed item." "files" ["label.hy"]
                "needs_edit" ["label.hy"] "next_goal" "Keep status labels clear."})
    (.write-text guidelines-file custom-guidelines :encoding "utf-8")
    (.write-text (/ root "label.hy") "(setv label \"draft\")\n" :encoding "utf-8")
    (.assertFalse case (.exists (/ root "GUIDELINES.arti")))
    (setv result (project_agent.critique
      {:invoke invoke :report {"requests" []} :snapshot {:root root}}
      (.read-text guidelines-file :encoding "utf-8") plan sample-patch)))
  (.assertEqual case (len calls) 1 "Critique must use one provider call.")
  (setv body (review-body case (get calls 0)))
  (.assertEqual case (.get body "guidelines") custom-guidelines)
  (.assertEqual case (.get body "patch") sample-patch)
  (.assertEqual case result {"sentence" observation "score" 8})
  (.assertIs case (type (get result "score")) int)
  body)

(defclass FixturePreflight [unittest.TestCase]
  (defn test_legacy_project_can_complete_a_recorded_review [self]
    (review-legacy-project self)))

(defclass ProjectCritiqueRubricTests [unittest.TestCase]
  (defn test_critique_sends_the_rubric_alongside_legacy_guidelines [self]
    (setv body (review-legacy-project self))
    (.assertIn self "rubric" body "Critique must send a separate rubric field in the review JSON body.")
    (setv source (get body "rubric"))
    (.assertIsInstance self source str "The rubric field must carry inspectable Lisp source.")
    (setv forms (try (list (hy.read-many source))
                     (except [error Exception] (.fail self (+ "Invalid rubric source: " (str error))))))
    (.assertEqual self forms
      ['(rubric
          (purpose (audience work) (intended-effect work) (actual-effect work))
          (elegance (compare work (simplify work)) (justify complexity))
          (enduring-merit (ignore reputation fashion)))])))
