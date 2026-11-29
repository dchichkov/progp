(import subprocess sys unittest)
(import pathlib [Path])

(defclass AbstractProcessDemoTests [unittest.TestCase]
  (defn test_standalone_demo_interleaves_two_processes [self]
    (setv cwd (Path.cwd) here (.resolve (Path __file__))
          candidates [(/ cwd "abstract") cwd (/ here.parent "abstract") here.parent]
          abstract (next (gfor path candidates
                           :if (and (= path.name "abstract") (.is_file (/ path "process.hy")))
                           path) None))
    (.assertIsNotNone self abstract "Could not locate abstract/process.hy")

    ;; Hy can set sys.executable to its own launcher. Use Python from the same environment.
    (setv python (Path sys.executable))
    (when (not (.startswith (.lower python.name) "python"))
      (setv python (/ (Path sys.exec_prefix) "bin" "python"))
      (when (not (.is_file python))
        (setv python (.with_name python "python3"))))
    (.assertTrue self (.is_file python) (str python))

    (defn run-hy [#* args]
      (try
        (subprocess.run [(str python) "-B" "-m" "hy" #* args]
                        :cwd abstract :capture_output True :text True)
        (except [error OSError]
          (.fail self (str error)))))

    (setv script (run-hy "process.hy"))
    (.assertEqual self script.returncode 0 script.stderr)

    (setv development (run-hy "-c" "(import process [demo]) (demo)"))
    (.assertEqual self development.returncode 0 development.stderr)
    (.assertTrue self (.strip development.stdout) "The original demo should print development output")
    (.assertIn self (.strip development.stdout) script.stdout)
    (.assertRegex self script.stdout "(?is)first.*?waiting.*?second.*?done.*?first.*?done")))

(when (= __name__ "__main__") (unittest.main))
