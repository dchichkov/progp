"Describe the callables actually bound to a running checked strategy."
(import inspect)
(import agent_forms [source-of])

(setv examples
  {"xref-find-definitions" '(xref-find-definitions "publish-review")
   "project-find-regexp" '(project-find-regexp "study-review")
   "document" '(document "GUIDELINES.md")
   "occur" '(occur "review" (document "GUIDELINES.md"))
   "source" '(source (car (xref-find-definitions "publish-review")) 5)
   "next-error" '(next-error result)
   "apropos" '(apropos "review")
   "describe-function" '(describe-function "obtain-review!")})

(defn help-bindings [grants]
  (defn apropos [term]
    (when (not (isinstance term str)) (raise (ValueError "Expected a name fragment.")))
    (sorted (gfor [name target] (.items grants)
                  :if (and (callable target) (in (.casefold term) (.casefold name))) name)))

  (defn describe-function [name]
    (setv target (when (isinstance name str) (.get grants name)))
    (when (not (callable target)) (raise (ValueError "No callable grant with that name.")))
    (setv args [] required [])
    (if (hasattr target "_params")
      (setv args (list target._params) required args)
      (for [param (.values (. (inspect.signature target) parameters))]
        (setv arg (.replace param.name "_" "-"))
        (cond
          (= param.kind inspect.Parameter.VAR_POSITIONAL) (.extend args ["&rest" arg])
          (in param.kind [inspect.Parameter.POSITIONAL_ONLY inspect.Parameter.POSITIONAL_OR_KEYWORD])
          (if (is param.default inspect.Parameter.empty)
            (do (.append args arg) (.append required arg))
            (.append args [arg])))))
    (setv example (.get examples name))
    {"name" name "arguments" args
     "example" (if example (source-of example) (+ "(" (.join " " [name #* required]) ")"))})

  {"apropos" apropos "describe-function" describe-function})
