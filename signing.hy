"Local Git SSH signatures. The trusted host owns one Ed25519 key per address."
(import errno hashlib shutil subprocess)
(import pathlib [Path])
(import tempfile [TemporaryDirectory])
(import identity [state-directory])
(import owners [owner-address])

(defn signer [address [create False]]
  (owner-address address)
  (setv keys (/ (state-directory) "signers")
        entry (/ keys (.hexdigest (hashlib.sha256 (.encode address))))
        program (shutil.which "ssh-keygen"))
  (when (not program) (raise (ValueError "SSH commit signatures require ssh-keygen.")))
  (when (and create (not (.is-dir entry)))
    (.mkdir keys :mode 0o700 :parents True :exist-ok True)
    ;; Rename a complete bundle so concurrent first publications always use the same key.
    (with [temp (TemporaryDirectory :dir keys)]
      (setv bundle (/ (Path temp) "signer"))
      (.mkdir bundle :mode 0o700)
      (subprocess.run [program "-q" "-t" "ed25519" "-N" "" "-C" address "-f" (str (/ bundle "key"))] :check True)
      (.write-text (/ bundle "allowed") (+ address " " (.read-text (/ bundle "key.pub"))))
      (try (.rename bundle entry)
           (except [error OSError]
             (when (not (and (in error.errno [errno.EEXIST errno.ENOTEMPTY]) (.is-dir entry))) (raise))))))
  (when (not (.is-file (/ entry "allowed"))) (raise (ValueError f"No trusted local signer for {address}.")))
  ["-c" "gpg.format=ssh" "-c" (+ "gpg.ssh.program=" program)
   "-c" (+ "user.signingkey=" (str (/ entry "key")))
   "-c" (+ "gpg.ssh.allowedSignersFile=" (str (/ entry "allowed")))])
