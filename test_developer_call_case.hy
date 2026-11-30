(import os unittest)
(import pathlib [Path])
(import tempfile [TemporaryDirectory])
(import unittest.mock [patch])
(import project_agent [experiment])
(import project_fixture [check-fixture replay])
(import project_trials [seed])

(setv shift ["shift_value" "def shift(n, by): return n" "def shift(n, by): return n + by" "shift(7, 0)" 7]
      distinct ["count_values" "def distinct(xs): return len(xs)" "def distinct(xs): return len(set(xs))" "distinct([4])" 1])

(defn exercise [case product proposal wrong right]
  (setv [module before after public-call public-value] product
        filename (+ module ".py") goal (+ "Correct the result in " filename)
        task {"goal" goal "file" filename "before" before "after" after
              "public" (+ "import unittest\nimport " module "\nclass Public(unittest.TestCase):\n"
                          "    def test_existing_value(self):\n        self.assertEqual("
                          module "." public-call ", " (str public-value) ")\n")}
        provider (replay `(milestone ~goal [~filename] "Check more inputs.") proposal
                         `(edits (replace ~filename ~before ~after))
                         '(review "The corrected return value preserves the public example." 8))
        checks [])
  (defn observed-ci [checkout modules]
    (setv witness (/ (Path checkout) "test_value.hy")
          source (when (.is-file witness) (.read-bytes witness))
          code (.strip (.read-text (/ (Path checkout) filename)))
          result (check-fixture checkout modules))
    (.append checks [code (list modules) source result])
    result)
  (with [tmp (TemporaryDirectory)]
    (setv folder (Path tmp) repo (/ folder "repo"))
    (with [_ (patch.dict os.environ {"XDG_STATE_HOME" (str (/ folder "state"))})
           ci (patch "project_agent.check_project" :side-effect observed-ci)]
      (setv base (seed repo task)
            report (experiment repo base ["README.md" "GUIDELINES.md"] goal provider
                               (/ folder "run") :backend "fixture" :actor "calls@progp.test"))))
  (setv reds (lfor [code mods src r] checks :if (and (= code before) src (get r "failed")) [src r]))
  (.assertTrue case reds (+ "The proposed acceptance form must reach pinned CI: " (str (.get report "error"))))
  (.assertEqual case (len reds) 1)
  (setv [witness red] (get reds 0) log (get red "log"))
  (.assertTrue case (any (gfor [code mods src r] checks
    (and (= code before) (get r "passed") (= (get r "tests") 1)
         (or (in "FixturePreflight" (str mods)) (and src (in "test_value" mods)))))) "No isolated passing preflight on the baseline")
  (.assertEqual case (.count log "FAIL:") 1 log)
  (.assertNotIn case "ERROR:" log)
  (.assertTrue case (or (in f"AssertionError: {wrong} != {right}" log)
                        (in f"AssertionError: {right} != {wrong}" log)) log)
  (.assertEqual case (.get report "base") base)
  (.assertEqual case (.get report "status") "passed" (str (.get report "error")))
  (for [target ["test_value" "test_public"]]
    (.assertTrue case (any (gfor [code mods src r] checks
      (and (= code after) (in target mods) (get r "passed")
           (or (!= target "test_value") (= src witness)))) ) (+ "Missing green check: " target))))

(defclass FixturePreflight [unittest.TestCase]
  (defn test_existing_source_reply [self]
    (setv control "(import unittest shift_value)\n(defclass FixturePreflight [unittest.TestCase] (defn test_setup [self] (.assertTrue self (callable shift_value.shift))))\n(defclass Shift [unittest.TestCase] (defn test_shift [self] (.assertEqual self (shift_value.shift 7 4) 11)))\n")
    (exercise self shift `(acceptance "test_value.hy" ~control) 7 11)))

(defclass DeveloperCallCase [unittest.TestCase]
  (defn test_two_arguments [self]
    (exercise self shift '(acceptance "test_value.hy" (call-case "shift_value" "shift" [7 4] 11)) 7 11))
  (defn test_list_argument [self]
    (exercise self distinct '(acceptance "test_value.hy" (call-case "count_values" "distinct" [[4 4 6]] 2)) 3 2)))
