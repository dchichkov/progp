# Test, activate and publish revisions

Use SQLite to record evaluated revisions and route live calls. Use Git to publish a selected coder for review.

## Test and release a revision

A release policy is a Hy program. `deftests` gives a name to a suite of examples. Each clause pairs a symbol with an expression that produces test cases. `defrelease` expands to a function that runs that suite and activates the exact revision it tested.

```lisp
(deftests median-checks median-goal
  (examples  (get median-goal :examples))
  (orderings (get median-goal :holdout)))

(defrelease ship-median "local" median-checks)

(setv base (commit! store median-goal '(max left middle))
      candidate (commit! store median-goal winner base)
      expected (version store "local" "median"))
(ship-median store candidate expected)
((pin store "local" "median") 9 1 5)
```

Here `winner` is a value returned by `parallel-coder`. A quoted Articoder form works too. The last expression returns 5. The persistent revision ID hashes the program name, ordered parameters, canonical form and parent revision. The short digest printed by the coding harness identifies source alone. Two branches can therefore preserve distinct histories even when they arrive at the same form.

Run the example from the repository root. The default release uses the recorded Sol winner and works offline.

```sh
hy median_release.hy release
hy median_release.hy status
hy median_release.hy call 9 1 5
hy test_releases.hy -v
```

Try `hy median_release.hy release --form '(max left middle)'` to submit a regression. The command prints a candidate ID, shows the failed checks and exits with an error. The active median continues to return 5. Use `show REVISION` to inspect the stored form, parent chain, test definitions and failures. Use `rollback REVISION` to reactivate a previous deployment in the same environment. To generate a new candidate with the parallel harness, use `release --key-file /path/to/key`.

The store defaults to `articoder.sqlite3` in the working directory. Pass `--store PATH` before the command to select another store. CI evidence is keyed to the revision and the suite definition. Deployment checks that evidence and the expected active revision in one SQLite transaction. Concurrent publishers starting from the same active revision cannot overwrite one another. New calls resolve the updated route, and a callable already obtained through `pin` keeps its selected form. Deployment and rollback events survive process restarts.

## A program puts itself through CI

In a deployed Articoder form, `self` is an immutable reference to the revision pinned for this call. It can be bound with `let`, passed to another operation, or returned as a value. The runtime supplies the environment and test suite from the deployment that launched the call. This keeps an older invocation tied to its own revision and release policy even if the active route changes.

This is the executable body in `self_release.hy`. The original median uses five comparisons. On its first live call it submits a four-comparison implementation of itself.

```lisp
(do
  (ci! self)
  (let [next (revise! self '(max (min left middle) (min (max left middle) right)))]
    (do (ci! next) (deploy! next)))
  (max (min left middle) (max (min left right) (min middle right))))
```

In a live call, `revise!` commits the quoted form as a child and returns its revision reference. `ci!` runs the inherited suite and returns a report. `deploy!` requires a passing report for that exact revision and suite, and checks that the caller's pinned revision is still active. The current call finishes on its original form. The next call resolves to the child. Calling `(deploy! self)` on an already active revision is idempotent.

Inside a CI example, `(ci! self)` returns a receipt with `:status :running` for the enclosing check. A child proposal gets its prospective content address, a check of that child returns `:deferred`, and deployment returns the target reference. These operations leave the revision store and live route unchanged during the example. The enclosing CI run records its verdict after evaluating the cases.

Run `hy self_release.hy` for an in-memory demonstration using all 130 median checks. The coding harness still requests the smaller arithmetic grammar for scalar repair tasks. Running stored revisions also supports `self`, `let`, `do` and the lifecycle forms above.

## Inspect a revision from Lisp

A running program can inspect its pinned `self`, its ancestors, and children returned by `revise!`. The same expressions work from the command line. After `hy median_release.hy release`, try:

```sh
hy median_release.hy inspect '(source self)'
hy median_release.hy inspect '(let [prev (parent self)] (diff prev self))'
hy median_release.hy inspect '(evidence self)'
```

| Form | Returned value |
| --- | --- |
| `(source self)` | The parsed Lisp form, as data. |
| `(parent self)` | A revision reference usable in another form, or `None` at the root. |
| `(diff (parent self) self)` | A list of subtree replacements with `:path`, `:before` and `:after`. Paths use zero-based child indexes, including the operator at index 0. A change of arity replaces the enclosing subtree. A root compares against empty source, and identical forms return an empty list. |
| `(evidence self)` | Completed CI reports with suite ID, pass status, and case and failure counts by group. An unchecked revision returns an empty list. |

The command opens SQLite read-only. It defaults to the active local median; pass `--revision ID` to inspect a saved revision, including a researcher’s coder. During CI, introspection can read a prospective child's source and parent from memory before that child has been committed.

In Hy, `(revise-subtree! store id path before after)` in `releases` uses the same paths as `diff`. It checks the old form, validates the edited program and returns a child revision ID. For example, `(revise-subtree! store id [0] 'max 'min)` replaces the root operator. Given two tips, `(merge-preview store left right)` returns their common base, the combined form for a clean merge, or the paths and subtrees in conflict. The preview leaves the store untouched.

## Publish a winner to Git

The serial and parallel harnesses load the checked-out `coder.arti` at startup. An experiment started from a clean checkout records its Git commit in the SQLite report. Given a run number with a winning challenger, the publisher creates a local review branch from that commit. Run these commands in the repository root, replacing `RUN` with the run number and `BRANCH` with the name printed by the publisher.

```sh
hy git_publish.hy RUN
git diff main...BRANCH -- coder.arti
git switch BRANCH
hy -m unittest test_releases test_researcher test_git_publish
hy coder.hy --fixture
```

Publishing uses a private Git index. The branch contains the winning form in `coder.arti`; its commit message records the incumbent, winner, benchmark scores and base commit. Repeating publication returns the existing commit, and a branch edited during review stays protected. After review, `git switch main` and `git merge BRANCH` make the winning coder available to new harness processes. SQLite continues to hold experiment history and local deployment routes.

For a report created before Git integration, supply `--legacy-base COMMIT`. The publisher checks that the commit contains the benchmarked incumbent and marks the base as reconstructed. A run made in a dirty checkout can still be benchmarked locally; start a fresh run after committing the inputs to obtain a publishable result.

## Git commit signatures

Articoder sets both the Git author and committer to the acting agent’s address. The host creates a local Ed25519 signing key on that address’s first publication, signs with Git’s SSH signature format, and verifies the commit before updating the branch. The project run records the author in `report.json`. The researcher records its publishing identity in the experiment report.

Signing requires Git with SSH signing support and `ssh-keygen`. Keys and per-address allowed-signers files live under `$XDG_STATE_HOME/articoder/signers/`, defaulting to `~/.local/state/articoder/signers/`. Keep that operator directory outside project checkouts. The public key in `key.pub` can be distributed to another verifier. Trust is local until that verifier accepts the key. To verify a project commit on this host, run from the checkout with the address and commit from its report:

```sh
hy -c '(import git_publish [verify-author]) (verify-author "." "COMMIT" "worker@progp.test")'
```
