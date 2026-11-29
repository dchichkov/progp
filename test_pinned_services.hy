(import hy inspect operator proc unittest)
(import contextlib [closing])
(import prog_eval [Need compile-prog read-form read-prog])
(import prog_store [Space])
(import releases [open-store])

(defn waiting-id [case state name]
  (.assertEqual case (.get state "status") "waiting")
  (setv request (.get state "request" {}))
  (.assertEqual case (.get request "name") name)
  (get request "id"))

(defclass PinnedServiceTests [unittest.TestCase]
  (defn test_waiting_process_keeps_its_admitted_service [self]
    (setv serve (getattr proc (hy.mangle "serve!") None))
    (.assertTrue self (callable serve) "Missing proc.serve!")
    (.assertIn self "services" (. (inspect.signature proc.launch) parameters))
    (setv effects []
          caps {"need" Need "+" operator.add "-" operator.sub "emit" effects.append}
          app (compile-prog (read-prog "(defprog app [] (+ (need \"score\" 9 4) (need \"mail\")))") caps))
    (with [db (closing (open-store ":memory:"))]
      (setv space (Space db caps)
            original (.commit space (read-form "(defprog score [x y] (emit x) (+ (- x y) 100))"))
            successor (.commit space (read-form "(defprog score [x y] (emit x) (+ (- x y) 200))") original)
            bindings {"score" original}
            old (proc.launch app [] :services bindings)
            initial (proc.observe old)
            old-id (waiting-id self initial "score"))
      (.assertIn self "services" initial)
      (.assertEqual self (get initial "services") {"score" original.id})
      (setv exposed (proc.observe old))
      (setv (get (get exposed "services") "score") successor.id
            (get bindings "score") successor
            fresh (proc.launch app [] :services bindings)
            fresh-view (proc.observe fresh)
            fresh-id (waiting-id self fresh-view "score"))
      (.assertEqual self (.get fresh-view "services") {"score" successor.id})
      (.assertEqual self (proc.observe old) initial)

      (for [[request-id revision-id] [[fresh-id original.id] [old-id successor.id]]]
        (with [(.assertRaises self ValueError)] (serve old request-id revision-id))
        (.assertEqual self (proc.observe old) initial)
        (.assertEqual self effects []))

      (serve old old-id original.id)
      (setv mail-view (proc.observe old) mail-id (waiting-id self mail-view "mail"))
      (.assertEqual self effects [9])
      (with [(.assertRaises self ValueError)] (serve old old-id original.id))
      (.assertEqual self (proc.observe old) mail-view)
      (.assertEqual self effects [9])
      (proc.reply! old mail-id 7)
      (.assertEqual self (.get (proc.observe old) "result") 112)

      (serve fresh fresh-id successor.id)
      (proc.reply! fresh (waiting-id self (proc.observe fresh) "mail") 7)
      (.assertEqual self (.get (proc.observe fresh) "result") 212)
      (.assertEqual self effects [9 9]))))
