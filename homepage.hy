;; Standalone HTTP demonstration. Only the bundled abstract example is evaluated.
(import argparse hy sys)
(import http.server [BaseHTTPRequestHandler ThreadingHTTPServer])
(import pathlib [Path])
(import urllib.parse [urlsplit parse_qs])
(import homepage_view [render])

;; The original abstract examples import each other as sibling modules.
(sys.path.insert 0 (str (/ (. (.resolve (Path __file__)) parent) "abstract")))
(try
  (import self_edit :as demo)
  (import prog [prog])
  (finally (.pop sys.path 0)))

(defn writer-fn [form] (hy.eval form (vars demo)))
(defn lisp [form] (.removeprefix (hy.repr form) "'"))

(defn experiment [choice [extra ""]]
  (setv edit (writer-fn demo.writer)
        goal "Make f(3) return 5 in a single edit."
        call "(prog writer one-edit-goal\n      (hy.eval writer) 1)")
  (when (= choice "seed")
    (setv first (edit demo.seed (demo.gap-at-three demo.seed))
          got ((writer-fn first) 3))
    (return (render 1 "The coder falls short." goal
                    (+ "(fn [form gap]\n  (shift form (min gap 1)))\n\n" call) None
                    f"The seed is <code>(fn [x] (+ x 0))</code>. The coder, <code>writer</code>, shifts a literal by at most one, so the first try returns {got}. Give the coder itself to <code>prog</code>."
                    "revise" "Run the self-edit" extra)))
  (setv better (prog demo.writer demo.one-edit-goal edit 1))
  (when (= choice "revise")
    (return (render 2 "One literal changes." goal
                    (+ call "\n;; ⇒\n" (lisp better)) "2"
                    "The coder applied its own shift to its own limit. The judge tried this successor on the seed and accepted it."
                    "apply" "Run the revised coder")))
  (setv repaired (prog demo.seed demo.gap-at-three (writer-fn better) 1)
        result ((writer-fn repaired) 3))
  (render 3 "The successor edits." goal
          (+ "(prog seed gap-at-three\n      (hy.eval better) 1)\n;; ⇒\n" (lisp repaired)) "2"
          f"Apply that form to 3 and it returns <output>{result}</output>. The revised coder closed the gap in one edit."
          "seed" "Reset experiment"))

(defn page [target]
  (setv url (urlsplit target))
  (when (!= url.path "/")
    (return #(404 "<!doctype html><title>Not found</title><h1>Not found</h1>")))
  (when (> (len target) 2048)
    (return #(414 "<!doctype html><title>Request too long</title><h1>Request too long</h1>")))
  (setv query (parse_qs url.query :keep-blank-values True)
        ids (.get query "example" ["seed"])
        choice (get ids 0))
  (when (or (- (set query) #{"example"}) (!= (len ids) 1))
    (setv choice ""))
  (when (in choice ["seed" "revise" "apply"])
    (return #(200 (experiment choice))))
  ;; Bookmarked links from the first demo still return their fixed results.
  (setv legacy {"arithmetic" (+ 1 (* 2 3)) "clamp" (min 5 (max 0 9)) "score" (max 2 7 4)})
  (when (in choice legacy)
    (return #(200 (experiment "seed" f"<p>Example result: <output>{(get legacy choice)}</output></p>"))))
  #(400 "<!doctype html><title>Unknown example</title><h1>Unknown example</h1><a href='/'>Return to the experiment</a>"))

(defclass Handler [BaseHTTPRequestHandler]
  (defn do_GET [self]
    (setv [status html] (page self.path)
          body (.encode html "utf-8"))
    (.send_response self status)
    (.send_header self "Content-Type" "text/html; charset=utf-8")
    (.send_header self "Content-Length" (str (len body)))
    (.send_header self "X-Content-Type-Options" "nosniff")
    (.end_headers self)
    (.write self.wfile body)))

(defn main []
  (setv parser (argparse.ArgumentParser :description "Serve the standalone Articoder homepage"))
  (.add_argument parser "--bind" :default "127.0.0.1")
  (.add_argument parser "--port" :type int :default 8080)
  (setv options (.parse_args parser))
  (with [server (ThreadingHTTPServer #(options.bind options.port) Handler)]
    (.serve_forever server)))

(when (= __name__ "__main__")
  (main))
