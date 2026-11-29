(import os sys unittest)
(import tempfile [TemporaryFile])

(defclass CIProcessDescriptors [unittest.TestCase]
  (defn test_current_process_can_enumerate_open_descriptors [self]
    ;; On macOS, Python uses this list to close descriptors before spawning a child.
    (when (= sys.platform "darwin")
      (with [opened (TemporaryFile)]
        (.assertIn self (str (.fileno opened)) (os.listdir "/dev/fd"))))))
