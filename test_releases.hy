(require releases [deftests defrelease])
(import concurrent.futures [ThreadPoolExecutor])
(import contextlib [closing redirect-stdout])
(import io [StringIO])
(import pathlib [Path])
(import tempfile [TemporaryDirectory])
(import threading [Barrier])
(import unittest)
(import releases [open-store commit! revision version ci! evidence deploy! rollback! pin lineage deployments
                  inspect-revision RevisionRef])
(import median_release [median-checks recorded-winner ship-median])
(import parallel [median-goal demo])
(import programs [clamp-goal])
(import self_release [upgrading-median])

(deftests sample median-goal (one [[[1 2 3] 2]]))
(defrelease ship-sample "preview" sample)

(defclass Releases [unittest.TestCase]
  (defn setUp [self]
    (setv temp (TemporaryDirectory))
    (.addCleanup self temp.cleanup)
    (setv self.path (/ (Path temp.name) "revisions.sqlite3")
          self.store (open-store self.path))
    (.addCleanup self self.store.close)
    (setv self.root (commit! self.store median-goal (get median-goal :initial))
          self.first (commit! self.store median-goal recorded-winner self.root)
          self.other (commit! self.store median-goal '(min (max left middle) (max (min left middle) right)) self.root)))

  (defn test-content-and-parent [self]
    (.assertEqual self self.first (commit! self.store median-goal (+ "  " (get (revision self.store self.first) :source)) self.root))
    (setv child (commit! self.store median-goal recorded-winner self.other))
    (.assertNotEqual self child self.first)
    (.assertEqual self (lineage self.store child) [child self.other self.root])
    (with [(.assertRaises self ValueError)] (commit! self.store clamp-goal 'value self.root))
    (with [(.assertRaises self ValueError)] (commit! self.store median-goal "(print left)"))
    (with [(.assertRaises self ValueError)] (commit! self.store median-goal 'left "missing")))

  (defn test-ci-and-durable-routing [self]
    (with [(.assertRaises self ValueError)] (deploy! self.store "local" self.first median-checks None))
    (ci! self.store self.first sample)
    (with [(.assertRaises self ValueError)] (deploy! self.store "local" self.first median-checks None))
    (ship-median self.store self.first None)
    (with [(.assertRaises self ValueError)] (ship-median self.store self.root self.first))
    (with [other-store (closing (open-store self.path))]
      (.assertFalse self (get (evidence other-store self.root) 0 :passed))
      (.assertEqual self (version other-store "local" "median") self.first)
      (.assertEqual self ((pin other-store "local" "median") 9 3 -8) 3)
      (.assertEqual self (len (deployments other-store "local" "median")) 1)))

  (defn test-pins-and-rollback [self]
    (setv partial (commit! self.store median-goal 'middle self.first))
    (ship-sample self.store self.first None)
    (setv earlier (pin self.store "preview" "median"))
    (ship-sample self.store partial self.first)
    (.assertEqual self ((pin self.store "preview" "median") 3 9 2) 9)
    (.assertEqual self (earlier 3 9 2) 3)
    (ci! self.store self.other sample)
    (with [(.assertRaises self ValueError)] (rollback! self.store "preview" self.other sample partial))
    (rollback! self.store "preview" self.first sample partial)
    (.assertEqual self ((pin self.store "preview" "median") 3 9 2) 3)
    (.assertIsNone self (version self.store "local" "median"))
    (.assertEqual self (lfor event (deployments self.store "preview" "median") (get event 0))
                 ["deploy" "deploy" "rollback"]))

  (defn test-racing-publishers [self]
    (ci! self.store self.first median-checks)
    (ci! self.store self.other median-checks)
    (setv ready (Barrier 2 :timeout 5))
    (defn publish [ident]
      (with [store (closing (open-store self.path))]
        (.wait ready)
        (try (deploy! store "local" ident median-checks None)
             (except [ValueError] None))))
    (with [pool (ThreadPoolExecutor :max-workers 2)]
      (setv results (list (.map pool publish [self.first self.other]))))
    (.assertEqual self (.count results None) 1)
    (.assertIn self (version self.store "local" "median") results)
    (.assertEqual self (len (deployments self.store "local" "median")) 1))

  (defn test-self-release [self]
    (setv parent (commit! self.store median-goal upgrading-median))
    (ship-median self.store parent None)
    (.assertEqual self (version self.store "local" "median") parent)
    (.assertEqual self (.fetchone (.execute self.store "SELECT count(*) FROM revisions WHERE parent=?" [parent])) #(0))
    (setv running (pin self.store "local" "median"))
    (.assertEqual self (running 9 1 5) 5)
    (setv active (version self.store "local" "median"))
    (.assertEqual self (get (revision self.store active) :parent) parent)
    (.assertEqual self (get (revision self.store active) :form) recorded-winner)
    (.assertTrue self (get (evidence self.store active) 0 :passed))
    (with [(.assertRaisesRegex self ValueError "Active revision changed")] (running 9 1 5))
    (.assertEqual self (len (deployments self.store "local" "median")) 2)
    (.assertEqual self ((pin self.store "local" "median") 9 1 5) 5))

  (defn test-self-ci-status [self]
    (setv source '(let [me self] (ci! me))
          parent (commit! self.store median-goal source)
          report (ci! self.store parent sample)
          failure (get report :groups 0 "failures" 0))
    (.assertFalse self (get report :passed))
    (.assertIn self "running" failure)
    (.assertIn self parent failure)
    (.assertEqual self (len (evidence self.store parent)) 1)
    (.assertIsNone self (version self.store "local" "median")))

  (defn test-inspect-revisions [self]
    (defn query [ident expr] (inspect-revision self.store ident expr))
    (.assertEqual self (query self.first "(source self)") recorded-winner)
    (.assertEqual self (query self.first "(parent self)") (RevisionRef self.root))
    (.assertIsNone self (query self.root "(parent self)"))
    (.assertEqual self (query self.root "(diff (parent self) self)")
                  [{:path [] :before None :after (get median-goal :initial)}])
    (.assertEqual self (query self.first "(diff self self)") [])
    (setv child (commit! self.store median-goal '(min left middle) self.root))
    (.assertEqual self (query child "(let [prev (parent self)] (diff prev self))")
                  [{:path [0] :before 'max :after 'min}])
    (.assertEqual self (query self.first "(evidence self)") [])
    (ci! self.store self.first sample)
    (ci! self.store self.root median-checks)
    (setv report (get (query self.first "(evidence self)") 0))
    (.assertTrue self (get report :passed))
    (.assertEqual self (get report :groups) [{:name "one" :cases 1 :failures 0}])
    (.assertFalse self (get (query self.first "(evidence (parent self))") 0 :passed))
    (for [invalid ["(source)" "(parent self self)" "(diff self)" "(source (parent self))"
                   "(do (source self) (ci! self))" "(deploy! self)" "(revise! self 'left)"]]
      (with [(.assertRaises self ValueError)] (query self.root invalid))))

  (defn test-inspect-proposed-child-during-ci-and-live [self]
    (setv body '(let [child (revise! self 'middle)]
                  (do (source child) (source (parent child)) (diff self child) (evidence child) middle))
          parent (commit! self.store median-goal body self.root))
    (ship-sample self.store parent None)
    (.assertEqual self (.fetchone (.execute self.store "SELECT count(*) FROM revisions WHERE parent=?" [parent])) #(0))
    (.assertEqual self ((pin self.store "preview" "median") 1 2 3) 2)
    (setv child (commit! self.store median-goal 'middle parent))
    (.assertEqual self (inspect-revision self.store child "(source (parent self))") body)
    (.assertEqual self (inspect-revision self.store child "(diff (parent self) self)")
                  [{:path [] :before body :after 'middle}]))

  (defn test-self-cannot-publish-untested-child [self]
    (for [source ['(do (deploy! (revise! self 'left)) middle)
                  '(let [child (revise! self 'left)] (do (ci! child) (deploy! child) middle))]]
      (setv previous (version self.store "preview" "median")
            parent (commit! self.store median-goal source previous))
      (ship-sample self.store parent previous)
      (with [(.assertRaisesRegex self ValueError "passing run")]
        ((pin self.store "preview" "median") 1 2 3))
      (.assertEqual self (version self.store "preview" "median") parent)
      (setv child (commit! self.store median-goal 'left parent))
      (.assertFalse self (any (gfor report (evidence self.store child) (get report :passed))))))

  (defn test-self-redeploy [self]
    (setv parent (commit! self.store median-goal '(let [me self] (do (ci! me) (deploy! me) middle))))
    (ship-sample self.store parent None)
    (.assertEqual self ((pin self.store "preview" "median") 1 2 3) 2)
    (.assertEqual self (len (deployments self.store "preview" "median")) 1))

  (defn test-parallel-winner [self]
    (setv source (get (revision self.store self.first) :source))
    (with [(redirect-stdout (StringIO))]
      (setv winner (demo (fn [policy prompt] {"fixture" True "source" source}))))
    (.assertEqual self (commit! self.store median-goal winner self.root) self.first)
    (with [(.assertRaises self ValueError)] (commit! self.store median-goal winner self.other))))

(when (= __name__ "__main__") (unittest.main))
