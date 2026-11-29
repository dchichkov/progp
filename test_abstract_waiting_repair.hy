(import hy importlib sys unittest)
(import pathlib [Path])

(defn load-example [case]
  (setv cwd (Path.cwd)
        here (.resolve (Path __file__))
        directory (next (gfor p [(/ cwd "abstract") cwd (/ here.parent "abstract") here.parent]
                          :if (and (= p.name "abstract") (.is_file (/ p "self_edit.hy"))) p) None))
  (.assertIsNotNone case directory "Could not locate the abstract example")
  (.insert sys.path 0 (str directory))
  (try
    #((importlib.import_module "prog") (importlib.import_module "self_edit"))
    (finally (.pop sys.path 0))))

(defn callbacks [example calls]
  (defn judge [form]
    (.append calls #("judge" form))
    (if (= form example.seed)
        #("done" (example.gap-at-three form))
        #("waiting" #("judgment" form)
          (fn [score]
            (.append calls #("judgment reply" score))
            #("done" (or (- 5 score) None))))))
  (defn edit [form gap]
    (.append calls #("edit request" form gap))
    #("waiting" #("edit" form gap)
      (fn [amount]
        (.append calls #("edit" form amount))
        #("done" (example.shift form amount)))))
  #(judge edit))

(defn resume-for [case state request]
  (.assertIsInstance case state tuple)
  (.assertEqual case (len state) 3)
  (.assertEqual case (cut state 0 2) #("waiting" request))
  (setv resume (get state 2))
  (.assertTrue case (callable resume))
  resume)

(defclass FixturePreflight [unittest.TestCase]
  (defn test_real_seed_and_callback_contract [self]
    (setv [repair example] (load-example self)
          seed example.seed
          edited '(fn [x] (+ x 2))
          [judge edit] (callbacks example []))
    (.assertEqual self (repair.prog seed example.gap-at-three example.shift 1) edited)
    (.assertEqual self (judge seed) #("done" 2))
    (.assertEqual self ((resume-for self (edit seed 2) #("edit" seed 2)) 2) #("done" edited))
    (.assertEqual self ((resume-for self (judge edited) #("judgment" edited)) ((hy.eval edited) 3)) #("done" None))))

(defclass WaitingRepairTests [unittest.TestCase]
  (defn test_resume_edited_form_after_an_independent_repair_finishes [self]
    (setv [repair example] (load-example self)
          run (getattr repair (hy.mangle "prog-waiting") None))
    (.assertTrue self (callable run) "abstract/prog.hy must expose (prog-waiting form judge edit fuel)")
    (setv seed example.seed
          edited '(fn [x] (+ x 2))
          calls []
          [judge edit] (callbacks example calls)
          finish-edit (resume-for self (run seed judge edit 1) #("edit" seed 2)))
    (.assertEqual self calls [#("judge" seed) #("edit request" seed 2)])
    (setv finish-judgment (resume-for self (finish-edit 2) #("judgment" edited))
          pending-calls [#("judge" seed) #("edit request" seed 2) #("edit" seed 2) #("judge" edited)])
    (.assertEqual self calls pending-calls)

    (defn judge-now [form] #("done" (example.gap-at-three form)))
    (.assertEqual self
      (run (example.shift seed 1) judge-now (fn [form gap] #("done" (example.shift form gap))) 1)
      #("done" edited))
    (.assertEqual self calls pending-calls)

    (setv score ((hy.eval edited) 3))
    (.assertEqual self (finish-judgment score) #("done" edited))
    (.assertEqual self calls [#* pending-calls #("judgment reply" 5)])

    (setv declined #("failed" "edit declined"))
    (defn waiting-edit [form gap]
      #("waiting" #("edit" form gap) (fn [reply] declined)))
    (setv decline-edit (resume-for self (run seed judge-now waiting-edit 1) #("edit" seed 2)))
    (.assertIs self (decline-edit None) declined)))

(when (= __name__ "__main__") (unittest.main))
