(import ast inspect json re subprocess sysconfig time unittest)
(import pathlib [Path])
(import tempfile [TemporaryDirectory])
(import unittest.mock [patch])
(import project_fixture [check-fixture])
(import project_trials :as trials)
(import test_paired_study_command [command deployed-store])

(defn task-target [case task]
  (setv module (. (Path (get task "file")) stem)
        tree (ast.parse (get task "hidden"))
        names (set (lfor node (ast.walk tree)
                         :if (and (isinstance node ast.ImportFrom) (= node.module module))
                         item node.names item.name)))
  (when (not names)
    (setv names (set (lfor node (ast.walk tree)
                           :if (and (isinstance node ast.Call)
                                    (isinstance node.func ast.Attribute)
                                    (isinstance node.func.value ast.Name)
                                    (= node.func.value.id module))
                           node.func.attr))))
  (.assertEqual case (len names) 1 (repr names))
  [module (next (iter names))])

(defn suite-pin [target cases]
  (setv [module function] target
        suite (json.dumps {"module" module "function" function "cases" cases} :sort-keys True))
  {"suite" suite "suite_sha256" (trials.digest suite)
   "case_ids" (lfor case cases (get case "id"))})

(defclass StudyFixture [unittest.TestCase]
  (defn setUp [self]
    (setv tmp (TemporaryDirectory))
    (.addCleanup self tmp.cleanup)
    (setv self.root (Path tmp.name)
          self.store (deployed-store self self.root)
          self.tasks (cut (trials.tasks) 0 2))
    (.assertEqual self (len self.tasks) 2)
    (setv [events intervals] self.tasks
          event-name (get events "name") interval-name (get intervals "name")
          self.targets (dfor task self.tasks (get task "name") (task-target self task))
          self.suites
            {event-name (suite-pin (get self.targets event-name)
                          [{"id" "host-stable-order" "args" [[716431 716409 716431]] "expected" [716431 716409]}
                           {"id" "host-repeat-only" "args" [[726437 726437]] "expected" [726437]}])
             interval-name (suite-pin (get self.targets interval-name)
                             [{"id" "host-overlapping-spans" "args" [[[840611 840623] [840619 840627]]] "expected" [[840611 840627]]}
                              {"id" "host-deliberately-wrong-end" "args" [[[852113 852127]]] "expected" [[852113 852128]]}])}
          self.verdicts {event-name #("passed" 2) interval-name #("holdout-failed" 1)}
          self.manifest (/ self.root "evaluator-suites.json"))
    (.write-text self.manifest (json.dumps self.suites) :encoding "utf-8"))

  ;; Use the real value runner and argument transport inside the enclosing test sandbox.
  (defn transport [self checkout modules program arguments * [request None] [deadline None]]
    (.assertIn self (list arguments) (list (.values self.targets)))
    (.assertEqual self modules [(get arguments 0)])
    (setv child (subprocess.run
      [(/ (Path (sysconfig.get-path "scripts")) "python3") "-B" "-c"
       "import hy, sys; hy.eval(hy.read(sys.argv.pop(1)), globals())" program #* arguments]
      :cwd checkout :input request :stdout subprocess.PIPE :stderr subprocess.STDOUT
      :encoding "utf-8" :errors "replace" :timeout 10))
    (.assertEqual self child.returncode 0 child.stdout)
    [child.returncode child.stdout])

  (defn run-study [self entry [external False]]
    (setv repeats 2
          out (/ self.root (+ entry (if external "-external" "-builtin")))
          sessions [] make-replay trials.fixture-model)
    (defn replay [task]
      (setv inputs [] delegate (make-replay task))
      (.append sessions #((get task "name") inputs))
      (fn [policy prompt]
        (.append inputs (repr [policy prompt]))
        (delegate policy prompt)))
    (with [_ (patch.object trials "tasks" :return-value self.tasks)
           _ (patch.object trials "fixture_model" :new replay)
           _ (patch "project_agent.check_project" :side-effect check-fixture)
           _ (patch "project_trials.check_project" :side-effect check-fixture)
           _ (patch "project_ci._run_sandbox" :side-effect self.transport)]
      (if (= entry "command")
        (command self (+ ["--fixture" "--store" (str self.store) "--out" (str out) "--repeats" (str repeats)]
                         (if external ["--external-holdouts" (str self.manifest)] [])))
        (trials.study self.store out repeats None
          #** (if external {"external_holdouts" self.suites} {}))))
    (setv path (/ out "report.json"))
    (.assertTrue self (.is-file path))
    (setv report (json.loads (.read-text path :encoding "utf-8")))
    (.assertEqual self (.get report "mode") "fixture")
    (.assertTrue self (.get report "ranking") (repr report))
    (.assertTrue self (.get report "transfer") (repr report))
    (.assertIn self "seconds" report)
    (setv rows (get report "trials") [pins _] (trials.read-strategies self.store))
    (.assertNotEqual self (. (get pins "winner") id) (. (get pins "incumbent") id))
    (.assertCountEqual self
      (lfor row rows #((get row "task") (get row "role") (get row "repeat")))
      (lfor task self.tasks role trials.roles n (range 1 (+ repeats 1)) #((get task "name") role n)))
    (.assertCountEqual self (lfor [name inputs] sessions name) (lfor row rows (get row "task")))
    (for [[name inputs] sessions]
      (.assertTrue self inputs name))
    (for [row rows]
      (setv commit (get row "commit")
            published (trials.git (/ out (get row "task")) "rev-parse" "--verify"
                                  (+ "refs/heads/" (get row "branch")))
            publication (json.loads (.read-text (Path (get row "run_report"))))
            pin (get pins (get row "role")))
      (.assertEqual self commit published)
      (.assertNotEqual self commit (get row "base"))
      (.assertEqual self (get publication "strategy" "revision") pin.id)
      (.assertEqual self (get publication "status") "passed"))
    [out rows sessions])

  (defn check-external [self row]
    (setv name (get row "task") pin (get self.suites name)
          [status passed] (get self.verdicts name) verdict (.get row "holdout"))
    (.assertEqual self (.get row "status") status (repr row))
    (.assertIsInstance self verdict dict (repr row))
    (.assertEqual self (.get verdict "commit") (get row "commit"))
    (.assertEqual self (.get verdict "suite_sha256") (get pin "suite_sha256"))
    (.assertCountEqual self (.get verdict "executed_case_ids" []) (get pin "case_ids"))
    (.assertEqual self (.get verdict "passed_count") passed)))

(defclass FixturePreflight [StudyFixture]
  (defn test_default_study_and_existing_verifier [self]
    (for [entry ["command" "function"]]
      (setv [out rows _] (.run-study self entry))
      (for [row rows]
        (.assertEqual self (get row "status") "passed" (repr row))
        (.assertIs self (get row "holdout" "passed") True)
        (.assertEqual self (get row "holdout" "tests") 2)
        (.assertNotIn self "suite_sha256" (get row "holdout")))
      ;; Validate the same two suites against real published rows using only the existing verifier.
      (when (= entry "command")
        (with [_ (patch "project_ci._run_sandbox" :side-effect self.transport)]
          (for [task self.tasks]
            (setv name (get task "name")
                  row (next (gfor row rows :if (= (get row "task") name) row))
                  probe (| row {"status" "published"})
                  pin (| (get self.suites name) {"commit" (get row "commit")}))
            (.pop probe "holdout")
            (trials.verify (/ out name) task probe (time.monotonic) :external-holdout pin)
            (.check-external self probe)))))))

(defclass ExternalHoldoutSelection [StudyFixture]
  (defn test_study_command_and_function_select_private_suites_by_task [self]
    (.assertIn self "--external-holdouts" (command self ["--help"] True)
               "The ordinary study command must accept a task-to-suite pin file.")
    (.assertIn self "external_holdouts" (. (inspect.signature trials.study) parameters)
               "study must accept the same task-to-suite pins directly.")
    (setv markers (set (lfor pin (.values self.suites)
                             marker (+ (get pin "case_ids")
                                       (re.findall "[0-9]{6}" (get pin "suite"))) marker)))
    (for [entry ["command" "function"]]
      (with [(.subTest self :entry entry)]
        (setv [_ rows sessions] (.run-study self entry True))
        (for [row rows] (.check-external self row))
        ;; Every fixture-model session belongs to one published developer/task row.
        (for [[name inputs] sessions input inputs marker markers]
          (.assertNotIn self marker input (+ "External case data reached a model on " name)))))))
