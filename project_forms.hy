(import hy re)
(import hy.models [Expression List String])
(import pathlib [Path])
(import agent_forms [checked-source])

(defn read-response [text [mail False] [agents False]]
  ;; Mail additionally admits quoted bodies, send! and :in-reply-to.
  (setv skeleton (re.sub #[["(?:[^"\\]|\\.)*"]] "@" text))
  (when (or (> (len text) 65536) (> (+ (.count skeleton "(") (.count skeleton "[")) (if agents 96 32))
            (re.search r"[\w-]@" skeleton)
            (and mail (re.search r"'(?!\()" skeleton))
            (not (re.fullmatch (if mail r"[a-z0-9@()\[\]\s!:'-]+" (if agents r"[a-z0-9@()\[\]\s!?'-]+" r"[a-z0-9@()\[\]\s-]+")) skeleton)))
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

(defn context-paths [paths entries]
  (when (not (and (isinstance paths List) (<= 1 (len paths) 6)))
    (raise (ValueError "Select one to six tracked context files.")))
  (setv paths (list (dict.fromkeys (map literal paths))))
  (when (not (<= (set paths) (set entries))) (raise (ValueError "Unknown context file.")))
  paths)

(defn milestone [form entries]
  (setv [claim paths followup] (parts form 'milestone 3))
  {"claim" (literal claim) "files" (context-paths paths entries) "next_goal" (literal followup)})

(defn acceptance [form root]
  (setv [name source] (map literal (parts form 'acceptance 2)))
  (when (or (not (re.fullmatch r"test_[a-z][a-z0-9_]*\.hy" name))
            (.exists (/ root name)) (.is-symlink (/ root name))
            (.exists (/ root (+ (. (Path name) stem) ".py"))))
    (raise (ValueError "Choose a fresh top-level test_*.hy module.")))
  [name source])

(defclass EditMatchError [ValueError])

(defn edits [form root selected test-name]
  (when (not (and (isinstance form Expression) (<= 2 (len form) 13) (= (get form 0) 'edits)))
    (raise (ValueError "Expected (edits change ...) with one to twelve changes.")))
  (setv pending {})
  (for [change (cut form 1 None)]
    (when (not (and (isinstance change Expression) change (in (get change 0) '(replace create))))
      (raise (ValueError "Expected a replace or create form.")))
    (setv create? (= (get change 0) 'create)
          [filename #* args] (parts change (get change 0) (if create? 2 3))
          name (literal filename) path (/ root name))
    (when (and (= path.suffix ".arti") (isinstance (get args -1) Expression))
      (setv args [#* (cut args 0 -1) (String (checked-source (get args -1)))]))
    (when (not (all (gfor arg args (and (isinstance arg String) (not (in "\x00" arg))))))
      (raise (ValueError "File edits require literal text.")))
    (setv args (list (map str args)))
    (when (not (and (re.fullmatch r"(?:[A-Za-z0-9_][A-Za-z0-9_-]*/)*[A-Za-z0-9_][A-Za-z0-9_.-]*\.(?:hy|arti|py|md)" name)
                    (= (.resolve path) path) (.is-dir path.parent)
                    (!= name test-name) (not (.startswith path.name "test_"))))
      (raise (ValueError f"Invalid project edit path: {name}")))
    (if create?
      (do (when (or (.exists path) (in name pending)) (raise (ValueError f"Path already exists: {name}")))
          (setv (get pending name) (get args 0)))
      (do (when (not (in name selected)) (raise (ValueError f"Select {name} before replacing text.")))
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
  pending)
