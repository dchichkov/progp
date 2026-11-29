(import importlib sys unittest)
(import pathlib [Path])

(defclass LongReferenceRepair [unittest.TestCase]
  (defn test_ready_callbacks_use_fuel_instead_of_the_host_stack [self]
    (.insert sys.path 0 (str (/ (. (Path __file__) parent) "abstract")))
    (try (setv kernel (importlib.import-module "prog")) (finally (.pop sys.path 0)))
    (setv edits [] fuel 2000)
    (defn edit [value evidence] (.append edits value) #("done" (+ value 1)))
    (defn judge [value] #("done" (- (+ fuel 1) value)))
    (try (setv final (kernel.prog-waiting 0 judge edit fuel))
         (except [RecursionError] (.fail self "A valid edit allowance must outlast the Python recursion limit.")))
    (.assertEqual self final #("failed" 1))
    (.assertEqual self edits (list (range fuel)))
    (.clear edits)
    (defn pause [value]
      (if (= value fuel)
        #("waiting" "review" (fn [evidence] #("done" evidence)))
        #("done" 1)))
    (setv wait (kernel.prog-waiting 0 pause edit fuel))
    (.assertEqual self (cut wait 0 2) #("waiting" "review"))
    (.assertEqual self ((get wait 2) None) #("done" fuel))
    (.assertEqual self edits (list (range fuel)))))
