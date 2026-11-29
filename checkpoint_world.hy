"""Exercise save, preview, promotion, and single-use recovery of live-world."""

(import argparse json sqlite3)
(import contextlib [closing])
(import copy [deepcopy])
(import pathlib [Path])

(import hy.models [Symbol])
(import live_checkpoint [Checkpoints])
(import live_preview)
(import live_world [authorize-skill contracts environment evaluate-skill holdouts pure])
(import prog_library [root])
(import prog_checkpoint [freeze thaw])
(import prog_eval [Need Suspension compile-prog read-prog start])
(import prog_live [resolve-need])
(import prog_store [Space])
(import releases [open-store])

(setv reading 12
      variants {"clamp" {"good" "(defprog clamp [x] (min 10 (max 0 x)))"
                         "bad" "(defprog clamp [x] (min 9 (max 0 x)))"}
                "offset" {"good" "(defprog offset [x] (+ 3 x))"
                          "bad" "(defprog offset [x] (+ x 4))"}})

(defn require-proof [condition message]
  (when (not condition) (raise (ValueError message))))

(defn skill-space [db [initialize False]]
  (setv space (Space db pure))
  (for [[name cases] (.items holdouts)]
    (authorize-skill space name cases)
    (when (and initialize (is (.active space environment name) None))
      (setv body (get contracts name 1)
            rev (.commit space `(defprog ~(Symbol name) [x] ~body)))
      (.activate space environment rev None)))
  space)

(defn world-space [db effects]
  (defn tick! []
    (require-proof (not effects) "tick! cannot be repeated.")
    (.append effects ["tick!"]))
  (defn mark! [label value]
    (.append effects [label value])
    value)
  (Space db {"need" Need "tick!" tick! "mark!" mark!}))

(defn begin-world [db effects]
  (setv world (world-space db effects)
        app (.commit world (read-prog (.read-text (/ root "live-world.arti") :encoding "utf-8"))))
  #(app (start app.runner reading)))

(defn check-break [pending effects]
  (require-proof (and (= effects [["tick!"]]) (isinstance pending Suspension)
                      (= pending.request.name "clamp") (= pending.request.args #(12)))
                 "Expected the first clamp request after exactly one tick!."))

(defn restore-world [db report]
  (setv effects (deepcopy (get report "effects"))
        world (world-space db effects)
        app (.load world (get report "revision")))
  (require-proof (and (= app.program "live-world") (= app.params #("reading")))
                 "Incompatible world program.")
  (setv pending (thaw (get report "checkpoint") app.runner))
  (require-proof (and (isinstance pending Suspension)
                      (in pending.request.name contracts)
                      (= (get report "contract") (get contracts pending.request.name 0)))
                 "Incompatible world contract.")
  #(pending effects))

(defn require-active [skills name]
  (setv rev (.active skills environment name))
  (require-proof (is-not rev None) f"No active revision for {name}.")
  rev)

(defn require-remaining [skills name effects]
  (setv current (require-active skills name))
  ;; After the offset mark, only the final clamp remains.
  (cond
    (= name "offset") (require-active skills "clamp")
    (not (any (gfor effect effects (= (get effect 0) "offset"))))
    (require-active skills "offset"))
  current)

(defn no-developer [need]
  (raise (ValueError f"No active revision for {need.name}.")))

(defn finish-world [pending effects space]
  (while (isinstance pending Suspension)
    (setv pending (resolve-need pending space environment no-developer)))
  {"result" pending "effects" effects})

(defclass PreviewRoutes []
  "Substitute one pinned revision on every lookup, without changing deployment."
  (defn __init__ [self routes rev]
    (setv self.routes routes self.rev rev))
  (defn active [self scope name]
    (if (and (= scope environment) (= name self.rev.program))
        self.rev
        (.get self.routes name))))

(defn preview-world [db checkpoints ident skills current variant]
  (setv routes (dfor name contracts name (.active skills environment name))
        candidate (.commit skills (read-prog (get variants current.program variant)) current))
  (defn simulate [saved rev]
    (setv [pending effects] (restore-world db saved))
    (finish-world pending effects (PreviewRoutes routes rev)))
  (setv receipt (live_preview.preview checkpoints ident skills environment
                                      candidate simulate (fn [rev] (evaluate-skill rev (get holdouts rev.program)))))
  {"candidate" candidate.id "preview" receipt})

(defn promote-world [checkpoints ident skills path]
  (setv saved (json.loads (.read-text path :encoding "utf-8"))
        candidate (.load skills (get saved "candidate"))
        active (live_preview.promote checkpoints ident skills environment candidate
                                     (get saved "preview")))
  {"id" ident "active" active})

(defn connection [args]
  (if (in args.command ["save" "run"])
      (open-store (str args.db))
      (sqlite3.connect (+ (.as-uri (.resolve args.db))
                          (if (= args.command "inspect") "?mode=ro" "?mode=rw"))
                       :uri True)))

(defn execute [db args]
  (when (= args.command "run")
    (setv skills (skill-space db True) effects [] [_ pending] (begin-world db effects))
    (return (finish-world pending effects skills)))
  (when (= args.command "save")
    (setv checkpoints (Checkpoints db))
    (skill-space db True)
    (setv effects [] [app pending] (begin-world db effects))
    (check-break pending effects)
    (setv ident (.save checkpoints app.id (freeze pending app.runner) effects
                       (get contracts pending.request.name 0)))
    (return {"id" ident}))
  (setv checkpoints (Checkpoints db :initialize False)
        reader (compile-prog '(defprog lookup [id] (inspect id)) (.operations checkpoints))
        report (reader args.id))
  (when (= args.command "inspect") (return report))
  (setv [pending effects] (restore-world db report)
        skills (skill-space db))
  (when (= args.command "promote")
    (return (promote-world checkpoints args.id skills args.preview)))
  (setv current (require-remaining skills pending.request.name effects))
  (when (= args.command "preview")
    (return (preview-world db checkpoints args.id skills current args.variant)))
  ;; Restore and check the remaining routes before spending the durable claim.
  (.claim checkpoints args.id)
  (if args.stop_after_claim
      {"id" args.id "status" "stopped-after-claim"}
      (finish-world pending effects skills)))

(defn main []
  (setv cli (argparse.ArgumentParser :description __doc__
    :epilog "Run or save with --db PATH. Save prints an id; pass it as --id ID to inspect, preview, promote, or recover. Redirect preview JSON to a file and pass that file to promote --preview. Save can be recovered in another process; a stop after claim cannot."))
  (.add-argument cli "command" :choices ["save" "inspect" "preview" "promote" "recover" "run"])
  (.add-argument cli "--db" :required True :type Path)
  (.add-argument cli "--id" :help "checkpoint ID printed by save")
  (.add-argument cli "--variant" :type str.lower :choices ["good" "bad"] :default "good")
  (.add-argument cli "--preview" :type Path :help "JSON output from the preview command")
  (.add-argument cli "--stop-after-claim" :action "store_true"
                 :help "recover only: simulate stopping after the durable claim but before any new effects")
  (setv args (.parse-args cli))
  (when (and (not (in args.command ["save" "run"])) (not args.id))
    (.error cli "this command requires --id"))
  (when (and (= args.command "promote") (is args.preview None))
    (.error cli "promote requires --preview"))
  (when (and args.stop_after_claim (!= args.command "recover"))
    (.error cli "--stop-after-claim is only valid with recover"))
  (try
    (with [db (closing (connection args))]
      (when (!= args.command "inspect") (.execute db "PRAGMA foreign_keys = ON"))
      (setv output (execute db args)))
    (print (json.dumps output))
    (except [err Exception]
      (print (json.dumps {"error" (str err)}))
      (raise (SystemExit 1) :from None))))

(when (= __name__ "__main__") (main))
