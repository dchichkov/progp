(import unittest)
(import unittest.mock [patch])
(import pathlib [Path])
(import tempfile [TemporaryDirectory])
(import git_publish [git])
(import plan_submission [interface project-caps])
(import prog_eval [compile-prog])
(import repo_files [snapshot])

(defclass PlanHistoryTests [unittest.TestCase]
  (defn test-pinned-merge-history [self]
    (with [directory (TemporaryDirectory)]
      (setv root (Path directory))
      (git root "init" "-q")
      (git root "config" "--local" "user.name" "Plan History Test")
      (git root "config" "--local" "user.email" "history@example.test")
      (git root "config" "--local" "commit.gpgsign" "false")

      (defn commit [name]
        (.write-text (/ root name) name :encoding "utf-8")
        (git root "add" "--" name)
        (git root "commit" "-qm" name)
        (.strip (git root "rev-parse" "HEAD")))

      (setv base (commit "base"))
      (git root "checkout" "-qb" "history-left" base)
      (setv left (commit "left"))
      (git root "checkout" "-qb" "history-right" base)
      (setv right (commit "right"))
      (git root "merge" "--no-ff" "-qm" "merge" "history-left")
      (setv tip (.strip (git root "rev-parse" "HEAD"))
            repo {:snapshot (snapshot root tip)})
      (self.assertEqual (.split (git root "show" "-s" "--format=%P" tip)) [right left])

      (defn require-project [candidate]
        (when (not (is candidate repo))
          (raise (ValueError "unregistered project")))
        candidate)
      (setv caps (project-caps require-project)
            inspect (compile-prog '(defprog inspect [repo] [(version repo) (history repo)]) caps)
            later (commit "later")
            [version history] (inspect repo))
      (self.assertEqual version tip)
      (self.assertEqual (get history 0) tip)
      (self.assertCountEqual history [tip left right base])
      (self.assertNotIn later history)
      (with [mock-git (patch "git_publish.git" :side-effect (AssertionError "unexpected Git access"))]
        (for [name ["version" "history"]]
          (with [(self.assertRaisesRegex ValueError "unregistered project")]
            ((get caps name) (dict repo))))
        (.assert-not-called mock-git))))

  (defn test-interface-advertises-version-and-history [self]
    (setv forms (next (gfor section (cut interface 1 None) :if (= (get section 0) 'forms) section)))
    (for [signature ['(version repo) '(history repo)]] (self.assertIn signature forms))))
