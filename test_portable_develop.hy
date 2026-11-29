(import unittest test_project_prog)
(import contextlib [closing])
(import unittest.mock [patch])
(import hy.models [Integer])
(import agent_forms [source-of])
(import plan_submission [interface project-caps])
(import prog_eval [compile-prog read-prog])
(import prog_search [best])
(import prog_store [Space])
(import releases [open-store])

(setv branch-developer
  '(defprog choose [repo worker goal]
     (let [ready? (fn [p] (satisfies? p goal))
           repair (fn [p] (develop p (fn [v] (if (ready? v) None goal)) worker 1))]
       (best (pmap repair (fork repo 2)) (fn [p] (if (ready? p) 1 None))))))

(defclass PortableDevelopment [unittest.TestCase]
  (defn test_model_submission_repairs_two_real_git_forks [self]
    (.assertTrue self (callable (.get (project-caps) "develop")) "Missing shared develop in checked Git plans.")
    (.assertIn self "(develop " (source-of interface))
    (with [_ (patch.object test_project_prog "branch_search" branch-developer)]
      (.test-model-plan-on-two-project-forks (test_project_prog.ProjectProgram))))
  (defn test_same_form_develops_stored_revisions_and_preserves_exhaustion [self]
    (with [db (closing (open-store ":memory:"))]
      (setv space (Space db {}) ops (.operations space) edits []
            seed (.commit space "(defprog value [] 1)"))
      (.assertTrue self (callable (.get ops "develop")) "Missing shared develop in SQLite operations.")
      (defn worker [p evidence]
        (.append edits [p.id evidence])
        (.edit space p [3] (get p.form 3) (Integer (+ 1 (p)))))
      (setv choose (compile-prog branch-developer (| ops {"best" best "satisfies?" (fn [p g] (= (p) g))})))
      (.assertEqual self ((choose seed worker 1)) 1)
      (.assertEqual self edits [])
      (.assertEqual self ((choose seed worker 2)) 2)
      (.assertEqual self edits [[seed.id 2] [seed.id 2]])
      (.assertEqual self ((.load space seed.id)) 1)
      (.clear edits)
      (with [_ (.assertRaisesRegex self ValueError "Edit budget exhausted")]
        (choose seed worker 4))
      (.assertEqual self edits [[seed.id 4]]))))

(defclass SharedDevelopEvidence [unittest.TestCase]
  (defn test_false_is_failure_evidence_in_both_public_environments [self]
    (with [db (closing (open-store ":memory:"))]
      (for [caps [(project-caps) (.operations (Space db {}))]]
        (.assertTrue self (callable (.get caps "develop")) "Shared checked develop is unavailable.")
        (setv events [] run (compile-prog (read-prog "(defprog caller [v judge edit] (develop v judge edit 1))") caps))
        (defn judge [value] (.append events ["judge" value]) (when (= value 0) False))
        (defn edit [value evidence] (.assertIs self evidence False) (.append events ["edit" value]) 1)
        (.assertEqual self (run 0 judge edit) 1)
        (.assertEqual self events [["judge" 0] ["edit" 0] ["judge" 1]])))))
