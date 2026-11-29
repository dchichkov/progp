(import os unittest project_fixture)
(import pathlib [Path])
(import tempfile [TemporaryDirectory])

(defclass FixtureNoBytecode [unittest.TestCase]
  (defn test-current-source-without-bytecode [self]
    (.assertTrue self (hasattr project_fixture "check_fixture")
      "The public check-fixture helper must exist.")
    (setv checker project_fixture.check_fixture)
    (.assertTrue self (callable checker))
    (setv saved (.pop os.environ "PYTHONDONTWRITEBYTECODE" None))
    (try
      (with [folder (TemporaryDirectory)]
        (setv checkout (Path folder)
              source (/ checkout "test_current_source.py")
              original None)
        (for [version [1 2 3]]
          (.write-text source
            (.format "import unittest

class CurrentSource(unittest.TestCase):
    def test_version(self):
        self.assertEqual({}, 1, 'source version witness')
" version)
            :encoding "utf-8")
          (os.utime source #(1700000000 1700000000))
          (setv metadata (.stat source)
                signature #(metadata.st-size metadata.st-mtime-ns))
          (if (is original None)
            (setv original signature)
            (.assertEqual self signature original))
          (setv result (checker checkout ["test_current_source"]))
          (with [(.subTest self :version version :check "current source")]
            (.assertEqual self (.get result "tests") 1)
            (.assertIs self (.get result "passed") (= version 1))
            (.assertIs self (.get result "failed") (!= version 1))
            (when (!= version 1)
              (.assertIn self
                (.format "AssertionError: {} != 1 : source version witness" version)
                (.get result "log" ""))))
          (with [(.subTest self :version version :check "bytecode")]
            (.assertEqual self (list (.rglob checkout "*.pyc")) []
              "check-fixture left bytecode in the checkout."))))
      (finally
        (when (is-not saved None)
          (setv (get os.environ "PYTHONDONTWRITEBYTECODE") saved))))))
