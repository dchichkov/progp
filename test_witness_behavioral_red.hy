(import unittest)
(import pathlib [Path])
(import tempfile [TemporaryDirectory])
(import unittest.mock [patch])
(import project_agent)
(import project_fixture [check-fixture])
(import project_witness [prove-witness])

(setv test-name "test_local_witness.hy"
      test-module "test_local_witness"
      regression-module "test_local_regression"
      old-feature "(defn value [] 1)\n(defn stable [] 7)\n"
      setup-case "  (defn test-ready [self]\n    (.assertEqual self state [] \"setup observed a mutation\"))\n"
      regression-source "(import unittest)\n(import local_feature [value stable])\n(defclass Regression [unittest.TestCase]\n  (defn test-stable [self] (.assertEqual self (stable) 7))\n  (defn test-value-type [self] (.assertIs self (type (value)) int)))\n")

(defn setup-source [kind]
  (cond
    (= kind "ordinary") (+ "(defclass FixturePreflight [unittest.TestCase]\n" setup-case ")\n")
    (= kind "inherited") (+ "(defclass SetupChecks []\n" setup-case ")\n"
                            "(defclass FixturePreflight [SetupChecks unittest.TestCase])\n")
    (= kind "decorated") (+ "(defn decorate [cls] cls)\n"
                            "(defclass [decorate] FixturePreflight [unittest.TestCase]\n" setup-case ")\n")
    (= kind "unmarked") ""))

(defn acceptance-source [kind setup-only]
  (+ "; Submitted witness — preserve these bytes.\n"
     "(import unittest)\n(import local_feature [value stable])\n(setv state [])\n"
     "(defclass Behavior [unittest.TestCase]\n"
     "  (defn test-stable [self] (.assertEqual self (stable) 7))\n"
     (if setup-only
       "  (defn test-value [self]\n    (.assertEqual self (value) 1)\n    (.append state (value))))\n"
       "  (defn test-value [self] (.assertEqual self (value) 2)))\n")
     (setup-source kind)))

(defn check-suite [root selector]
  (project_agent.check-project root [selector]))

(defn prove [root report source]
  (prove-witness {:checkout root :report report} {"goal" "Change the local feature value to 2."}
    (fn [feedback] [test-name source])
    (fn [selector] (check-suite root selector))))

(defclass WitnessBehavioralRed [unittest.TestCase]
  (defn test-a-setup-only-failure-cannot-freeze-a-witness [self]
    (for [kind ["ordinary" "inherited" "decorated"]]
      (with [subtest (.subTest self :kind kind)
             directory (TemporaryDirectory)
             checker (patch "project_agent.check_project" :side-effect check-fixture)]
        (setv root (Path directory) path (/ root test-name)
              source (acceptance-source kind True) report {})
        (.write-text (/ root "local_feature.hy") old-feature :encoding "utf-8")
        ;; unittest runs Behavior before FixturePreflight in the full module.
        (.write-bytes path (.encode source "utf-8"))
        (setv full (check-suite root test-module))
        (.assertIs self (.get full "failed") True)
        (.assertEqual self (.get full "tests") 3)
        (.assertIn self "setup observed a mutation" (.get full "log" ""))
        (.unlink path)
        (with [caught (.assertRaisesRegex self ValueError "Could not demonstrate the missing behavior")]
          (prove root report source))
        (.assertFalse self (.exists path) "A setup-only failure must not leave a frozen witness")
        (setv preflight (get report "witness" "attempts" 0 "preflight"))
        (.assertIs self (.get preflight "passed") True)
        (.assertEqual self (.get preflight "tests") 1))))

  (defn test-behavioral-red-freezes-source-and-keeps-full-checks [self]
    (for [kind ["ordinary" "inherited" "decorated" "unmarked"]]
      (with [subtest (.subTest self :kind kind)
             directory (TemporaryDirectory)
             checker (patch "project_agent.check_project" :side-effect check-fixture)]
        (setv root (Path directory) path (/ root test-name) feature (/ root "local_feature.hy")
              source (acceptance-source kind False) report {}
              expected (if (= kind "unmarked") 2 3))
        (.write-text feature old-feature :encoding "utf-8")
        (.write-text (/ root (+ regression-module ".hy")) regression-source :encoding "utf-8")
        (setv baseline (check-suite root regression-module))
        (.assertIs self (.get baseline "passed") True)
        (.assertEqual self (.get baseline "tests") 2)
        (setv gap (prove root report source) red (get report "red")
              entry (get report "witness" "attempts" 0))
        (.assertEqual self (get gap 0) test-name)
        (.assertIs self (.get red "failed") True)
        (.assertEqual self (.get red "tests") expected)
        (if (= kind "unmarked")
          (.assertNotIn self "preflight" entry)
          (do
            (setv preflight (get entry "preflight"))
            (.assertIs self (.get preflight "passed") True)
            (.assertEqual self (.get preflight "tests") 1)))
        (.assertTrue self (.is-file path))
        (.assertEqual self (.read-bytes path) (.encode source "utf-8"))
        (.write-text feature (.replace old-feature "[] 1" "[] 2") :encoding "utf-8")
        (for [[selector count] [[test-module expected] [regression-module 2]]]
          (setv final (check-suite root selector))
          (.assertIs self (.get final "passed") True (.get final "log" ""))
          (.assertEqual self (.get final "tests") count))
        (.assertEqual self (.read-bytes path) (.encode source "utf-8"))))))
