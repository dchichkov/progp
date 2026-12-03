(import hy re)
(import hy.models [Expression Integer List String Symbol])
(import pathlib [Path])
(import work [documents document-view])
(import list_forms [compile-write mutations read-value])
(import agent_forms [checked-source source-of])
(import prog_eval [compile-prog read-form read-prog])
(import prog_store [replace-subtree])
(import abstract.mail [lower-template-edit])

(defn _tagged [form tag]
  (and (isinstance form Expression) form (isinstance (get form 0) Symbol)
       (= (get form 0) tag)))

(defn _checked-edit-entry [change]
  (or (_tagged change 'edit-form)
      (and (or (and (_tagged change 'create) (= (len change) 3))
               (and (_tagged change 'replace) (= (len change) 4)))
           (_tagged (get change -1) 'defprog))))

(defn _read-checked-edits [text]
  (setv form (read-form text))
  (when (and (or (_tagged form 'edits) (_tagged form 'amend))
             (any (map _checked-edit-entry (cut form 1 None))))
    form))

(setv _quoted-literal #[["(?:[^"\\]|\\.)*"]]
      _tagged-acceptance-prefix (re.compile
        (+ r"\s*\(\s*acceptance\s+" _quoted-literal r"\s*(#\[([^][]+)\[)")))

(defn _mask-tagged-source [text]
  (setv opener (.match _tagged-acceptance-prefix text))
  (when opener
    (setv tag (.group opener 2))
    ;; Interpolated bracket strings are not literal source.
    (when (not (or (= tag "f") (.startswith tag "f-")))
      (setv closer (+ "]" tag "]") end (.find text closer (.end opener)))
      ;; The first closer ends the string; never mask anything after it.
      (when (>= end 0)
        (setv tail (cut text (+ end (len closer)) None))
        (when (re.fullmatch r"\s*\)\s*" tail)
          (+ (cut text 0 (.start opener 1)) "@" tail))))))

(defn read-response [text [mail False] [agents False] [lists False] [project-edits False]]
  ;; Mail additionally admits quoted bodies, send! and :in-reply-to.
  (setv skeleton (re.sub _quoted-literal "@"
                   (or (when (<= (len text) 65536) (_mask-tagged-source text)) text)))
  (when (or (> (len text) 65536) (> (+ (.count skeleton "(") (.count skeleton "[")) (if agents 96 32))
            (re.search r"[\w-]@" skeleton)
            (and mail (re.search r"'(?!\()" skeleton))
            (not (re.fullmatch (if mail r"[a-z0-9@()\[\]\s!:'-]+" (if agents r"[a-z0-9_@()\[\]\s!?'-]+" (if lists r"[a-z0-9@()\[\]\s'-]+" r"[a-z0-9@()\[\]\s-]+"))) skeleton)))
    (when (and project-edits (not mail) (<= (len text) 65536))
      (setv form (try (_read-checked-edits text) (except [ValueError] None)))
      (when (is-not form None) (return form)))
    (raise (ValueError "Expected a bare project form with quoted text arguments.")))
  (try (setv forms (list (hy.read-many text)))
       (except [error hy.errors.HySyntaxError] (raise (ValueError (str error)))))
  (when (!= (len forms) 1) (raise (ValueError "Expected one project form.")))
  (get forms 0))

(defn parts [form op count]
  (when (not (and (isinstance form Expression) (= (len form) (+ 1 count)) (= (get form 0) op)))
    (raise (ValueError f"Expected ({op} ...) with {count} arguments.")))
  (cut form 1 None))

(defn literal [value]
  (when (not (and (isinstance value String) (.strip value) (not (in "\x00" value))))
    (raise (ValueError "Expected a nonempty text literal.")))
  (str value))

(defclass UnknownContextFiles [ValueError]
  (defn __init__ [self paths]
    (.__init__ (super) "Unknown context file.")
    (setv self.paths paths)))

(defn context-paths [paths entries]
  (when (not (and (isinstance paths List) (<= 1 (len paths) 6)))
    (raise (ValueError "Select one to six tracked context files.")))
  (_tracked-paths paths entries))

(defn _tracked-paths [paths entries]
  (setv paths (list (dict.fromkeys (map literal paths)))
        tracked (set entries)
        unknown (lfor path paths :if (not (in path tracked)) path))
  (when unknown (raise (UnknownContextFiles unknown)))
  paths)

(defn milestone [form entries]
  (setv extended (and (_tagged form 'milestone) (= (len form) 5))
        [claim paths followup #* options] (parts form 'milestone (if extended 4 3)))
  (when extended
    (setv declaration (get options 0))
    (when (not (and (_tagged declaration 'needs-edit) (> (len declaration) 1)))
      (raise (ValueError "Expected (needs-edit path ...) with at least one tracked path.")))
    (setv entries (set entries)))
  (when (isinstance paths List)
    (setv paths (List (gfor p paths (if (in p '((todo) (guidelines))) (String (get documents (get p 0))) p)))))
  (setv plan {"claim" (literal claim) "files" (context-paths paths entries) "next_goal" (literal followup)})
  (when extended
    (setv (get plan "needs_edit") (_tracked-paths (cut declaration 1 None) entries)))
  plan)

(defn _call-data [value]
  (cond
    (isinstance value String) (str value)
    (isinstance value Integer) (int value)
    (isinstance value List) (lfor item value (_call-data item))
    True (raise (ValueError "call-case data must be strings, integers or lists."))))

(setv _call-case-tag 'call-case
      _call-case-fields '(["module" "shift_value"]
                          ["function" "shift"]
                          [[args ...] [7 4]]
                          [expected 11]))

(defn _call-case-form [column]
  (Expression [_call-case-tag #* (gfor field _call-case-fields (get field column))]))

(defn call-case-signature []
  (source-of (_call-case-form 0)))

(defn _call-case-source [form]
  (setv [module function args expected] (parts form _call-case-tag (len _call-case-fields))
        module (literal module)
        function (literal function)
        identifier r"[A-Za-z_][A-Za-z0-9_]*")
  (when (not (and (re.fullmatch (+ identifier "(?:[.]" identifier ")*") module)
                  (re.fullmatch identifier function)))
    (raise (ValueError "call-case requires a module name and a callable attribute name.")))
  (when (not (isinstance args List))
    (raise (ValueError "call-case positional arguments must be a list.")))
  (+ "(import importlib unittest)\n\n"
     "(defn _resolve []\n"
     "  (getattr (importlib.import-module " (hy.repr module) ") " (hy.repr function) "))\n\n"
     "(defclass FixturePreflight [unittest.TestCase]\n"
     "  (defn test_resolves_callable [self]\n"
     "    (self.assertTrue (callable (_resolve)))))\n\n"
     "(defclass ProductWitness [unittest.TestCase]\n"
     "  (defn test_value [self]\n"
     "    (self.assertEqual ((_resolve) #* " (hy.repr (_call-data args)) ") "
     (hy.repr (_call-data expected)) ")))\n"))

(defn call-case-help []
  (setv example (_call-case-form 1))
  (_call-case-source example)
  {"signature" (call-case-signature) "example" (source-of example)
   "note" "The example assumes shift_value.shift adds its two arguments."})

(defn acceptance [form root]
  (setv [name body] (parts form 'acceptance 2)
        ;; Direct Hy callers can splice a native string into the form.
        name (literal (if (is (type name) str) (String name) name))
        source (if (_tagged body _call-case-tag) (_call-case-source body) (literal body)))
  (when (or (not (re.fullmatch r"test_[a-z][a-z0-9_]*\.hy" name))
            (.exists (/ root name)) (.is-symlink (/ root name))
            (.exists (/ root (+ (. (Path name) stem) ".py"))))
    (raise (ValueError "Choose a fresh top-level test_*.hy module.")))
  [name source])

(defclass EditMatchError [ValueError])

(defn edit-work [form root selected pending]
  (import list_forms [render-edit])
  (defn content [doc]
    (setv name (get documents doc) path (/ root name))
    (when (or (.is-symlink path) (and (.exists path) (not (.is-file path))))
      (raise (ValueError f"Expected a regular work document: {name}")))
    (when (in name pending) (return (get pending name)))
    (when (.exists path)
      (when (not (in name selected)) (raise (ValueError f"Select ({doc}) in the milestone.")))
      (when (!= (.read-bytes path) (.encode (get selected name)))
        (raise (ValueError f"Work document changed since selection: {name}")))
      (return (get selected name)))
    (when (in name selected) (raise (ValueError f"Missing selected work document: {name}"))))
  (defn read [arg]
    (when (not (in (get arg 0) documents)) (raise (ValueError "Expected a work document in this edit.")))
    (document-view arg (content (get arg 0))))
  (defn operand [arg] (fn [repo env] (read-value arg read)))
  (defn write [repo base doc kind indices value]
    (setv name (get documents doc) old (or (content doc) "")
          [text result] (render-edit doc old kind indices value))
    (when (!= text old) (setv (get pending name) text))
    result)
  ((compile-write form operand) {:write-work write} {}))

(defn edit-path [root name test-name * [allow-tests False]]
  (setv path (/ root name))
  (when (not (and (re.fullmatch r"(?:[A-Za-z0-9_][A-Za-z0-9_-]*/)*[A-Za-z0-9_][A-Za-z0-9_.-]*\.(?:hy|arti|py|md)" name)
                  (.is-dir path.parent) (not (.is-symlink path)) (= (.resolve path) path)
                  (!= name test-name) (or allow-tests (not (.startswith path.name "test_")))))
    (raise (ValueError f"Invalid project edit path: {name}")))
  path)

(defn select-template-entry [name replacement]
  (hy.as-model `(edit-form ~name (template-edit (select!) ~replacement))))

(defn named-template-guidance [sources]
  (for [[name text] (.items sources)]
    (when (and (.endswith name ".arti") (not (.startswith (get (.rsplit name "/" 1) -1) "test_")))
      (try
        (setv program (read-prog text))
        (except [[ValueError SyntaxError]] (continue)))
      (when (= (get program 0) 'defprog)
        (setv example (select-template-entry name
          '(select! (quote (milestone "claim" ["value.hy"] "next goal")))))
        (try
          (lower-template-edit program (get example 2))
          (except [ValueError] (continue)))
        (setv path (.with-name (Path __file__) "template-edit-rule.arti")
              rule (compile-prog (read-prog (.read-text path :encoding "utf-8")) {}))
        (return (+ "\n" (.removeprefix (hy.repr (rule)) "'")
                   "\nPath-free example: " (.removeprefix (hy.repr example) "'"))))))
  "")

(defn _prog-source [form]
  (setv source (+ (.removeprefix (hy.repr form) "'") "\n"))
  (read-prog source)
  source)

(defn _edit-form [change root selected pending test-name]
  (setv named? (= (len change) 3)
        [filename #* operands] (parts change 'edit-form (if named? 2 4))
        name (literal filename)
        path (edit-path root name test-name))
  (when (!= path.suffix ".arti")
    (raise (ValueError "edit-form requires a .arti file.")))
  (when (not (in name selected))
    (raise (ValueError f"Select {name} before editing its forms.")))
  (when (not (.is-file path))
    (raise (ValueError f"Expected a regular selected file: {name}")))
  (setv pinned (get selected name))
  (when (!= (.read-bytes path) (.encode pinned))
    (raise (ValueError f"File changed since selection: {name}")))
  (when (and (not named?) (not (isinstance (get operands 0) List)))
    (raise (ValueError "Expected a vector of subtree indices.")))
  (setv text (.get pending name pinned) form (read-prog text)
        [indices old new] (if named? (lower-template-edit form (get operands 0)) operands)
        expected (replace-subtree form (list indices) old new)
        node form)
  (for [index indices] (setv node (get node index)))
  ;; Hy spans use one-based inclusive character columns. Preserve surrounding source.
  (setv lines (.splitlines text True)
        start (+ (sum (map len (cut lines 0 (- node.start-line 1)))) (- node.start-column 1))
        stop (+ (sum (map len (cut lines 0 (- node.end-line 1)))) node.end-column)
        result (+ (cut text 0 start) (.removeprefix (hy.repr new) "'") (cut text stop None)))
  (when (!= (read-prog result) expected)
    (raise (ValueError "The source span does not match the selected program subtree.")))
  (setv (get pending name) result)
  name)

(setv max-edit-changes 12)

(defn remaining-edits [parents]
  (- max-edit-changes (sum (gfor parent parents (- (len parent) 1)))))

(defn edits [form root selected test-name * [allow-tests False] [prior None] [history None]]
  (setv parents (if (is history None) (if (is prior None) [] [prior]) history)
        chain (if (_tagged form 'amend) [#* parents form] [form]))
  (when (and (_tagged form 'amend) (not (_tagged (get chain 0) 'edits)))
    (raise (ValueError "An amendment requires a preceding CI-failed edit.")))
  (for [[stage item] (enumerate chain)]
    (when (not (and (_tagged item (if stage 'amend 'edits)) (<= 1 (- (len item) 1) max-edit-changes)))
      (raise (ValueError (let [head (if stage "amend" "edits")] f"Expected ({head} change ...) with 1–{max-edit-changes} changes.")))))
  (setv entries (lfor [stage item] (enumerate chain) change (cut item 1 None) #(stage change))
        pending {} structural (set) created {})
  (when (< (remaining-edits chain) 0)
    (raise (ValueError f"A candidate may contain at most {max-edit-changes} changes across edits and amend.")))
  (for [[stage change] entries]
    (when (_tagged change 'edit-form)
      (.add structural (_edit-form change root selected pending test-name))
      (continue))
    (when (and (isinstance change Expression) change (in (get change 0) mutations))
      (edit-work change root selected pending)
      (continue))
    (when (not (and (isinstance change Expression) change (in (get change 0) '(replace create))))
      (raise (ValueError "Expected a replace, create, or edit-form entry.")))
    (setv create? (= (get change 0) 'create)
          [filename #* args] (parts change (get change 0) (if create? 2 3))
          name (literal filename) path (edit-path root name test-name :allow-tests allow-tests))
    (when (and (= path.suffix ".arti") (isinstance (get args -1) Expression))
      (setv definition (get args -1)
            source (if (_tagged definition 'defprog) (_prog-source definition) (checked-source definition))
            args [#* (cut args 0 -1) (String source)]))
    (when (not (all (gfor arg args (and (isinstance arg String) (not (in "\x00" arg))))))
      (raise (ValueError "File edits require literal text.")))
    (setv args (list (map str args)))
    (if create?
      (do (when (or (.exists path) (in name pending)) (raise (ValueError f"Path already exists: {name}")))
          (setv (get pending name) (get args 0))
          (setv (get created name) stage))
      (do (when (not (or (in name selected)
                         (< (.get created name stage) stage)))
            (raise (ValueError f"Select {name} before replacing text.")))
          (setv source (if (in name pending) (get pending name) (.decode (.read-bytes path)))
                [old new] args)
          (setv matches (.count source old))
          (when (or (not old) (= old new) (!= matches 1))
            (setv reason (cond (not old) "empty anchor" (= old new) "unchanged replacement"
                               True f"{matches} exact matches")
                  error (EditMatchError f"Rejected replacement in {name}: {reason} for {(repr (cut old 0 100))}.")
                  error.path name)
            (raise error))
          (setv (get pending name) (.replace source old new 1)))))
  ;; A text replacement after a structural edit must still leave a defprog.
  (for [name pending :if (in name structural)]
    (read-prog (get pending name)))
  pending)
