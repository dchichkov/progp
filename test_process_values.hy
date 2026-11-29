(import unittest proc)
(import contextlib [closing])
(import prog_eval [Need compile-prog read-prog])
(import prog_store [Space])
(import releases [open-store])

(defclass ProcessValueTests [unittest.TestCase]
  (defn test_stored_revision_and_process_as_values [self]
    (defn check-ref [ref tag ident]
      (.assertIn self (type ref) #(dict tuple list str))
      (.assertIn self tag (.lower (repr ref)))
      (.assertIn self (str ident) (repr ref)))
    (setv calls []
          echo (compile-prog (read-prog "(defprog echo [x] x)") {}))
    (with [db (closing (open-store ":memory:"))]
      (setv space (Space db {"record" calls.append})
            stored (.commit space (read-prog "(defprog stored [x] (let [ignored (record x)] x))"))
            producer (proc.launch echo [stored])
            produced (proc.observe producer))
      (.assertEqual self (get produced "status") "done" (.get produced "error"))
      (setv get-result (getattr proc "result" None))
      (.assertTrue self (callable get-result) "proc.result must be public")
      (.assertIs self (get-result producer) stored)
      (setv revision-id (getattr stored "revision_id" (getattr stored "id" None))
            revision-ref (get produced "result"))
      (.assertIsNotNone self revision-id)
      (check-ref revision-ref "revision" revision-id)

      (setv ask (compile-prog
                  (read-prog "(defprog ask [source data] (let [work (result source) answer (need \"program\" work source data)] (work answer)))")
                  {"result" get-result "need" Need})
            data {"items" [1]}
            consumer (proc.launch ask [producer data])
            waiting (proc.observe consumer))
      (.assertEqual self (get waiting "status") "waiting" (.get waiting "error"))
      (.assertEqual self calls [])
      (with [(.assertRaises self Exception)]
        (get-result consumer))
      (setv request (get waiting "request")
            args (get request "args"))
      (.assertEqual self (get request "name") "program")
      (.assertEqual self (get args 0) revision-ref)
      (check-ref (get args 1) "process" producer.id)
      (.append (get data "items") 2)
      (.append (get args 2 "items") 3)
      (proc.reply! consumer (get request "id") consumer)

      (setv done (proc.observe consumer))
      (.assertEqual self (get done "status") "done" (.get done "error"))
      (.assertIs self (get-result consumer) consumer)
      (.assertEqual self (len calls) 1)
      (.assertIs self (get calls 0) consumer)
      (check-ref (get done "result") "process" consumer.id)
      (.assertEqual self (get (proc.observe consumer) "result") (get done "result"))
      (setv saved (get done "evidence" 0 "request" "args"))
      (.assertEqual self (get saved 1) (get args 1))
      (.assertEqual self (get saved 2) {"items" [1]}))))
