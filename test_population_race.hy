(import os tempfile unittest)
(import contextlib [closing contextmanager])
(import hy.models [Expression Integer])
(import releases prog_search)
(import prog_store [Revision Space])

(setv policy-source "(defprog nominate [pool first-score second-score select] (if pool (select (select pool first-score 2) second-score 1) []))")

(defn narrow-policy [space wide]
  (setv [op name params body] wide.form
        [branch pool-test finish empty] body
        [select shortlist second-score limit] finish
        [rank pool first-score width] shortlist
        edited (Expression [op name params
          (Expression [branch pool-test
            (Expression [select (Expression [rank pool first-score (Integer 1)]) second-score limit])
            empty])]))
  (space.load (. (space.commit edited wide) id)))

(defn [contextmanager] population []
  (with [directory (tempfile.TemporaryDirectory)]
    (with [db (closing (releases.open-store (os.path.join directory "race.sqlite3")))]
      (setv space (Space db {}) trace []
            tasks [[0 9 9 9] [0 1 10 99] [5 6 9 99] [5 6 5 99] [5 6]])
      ;; Stored programs choose a slot; the host task scores that choice.
      (defn answer [slot [parent None]]
        (space.commit f"(defprog answer [observe] (observe {slot}))" parent))
      (setv incumbent (answer 0)
            [a b c d] (lfor slot (range 1 5) (space.load (. (answer slot incumbent) id)))
            duplicate (space.load a.id)
            pool [a duplicate b c d incumbent]
            labels {incumbent.id "incumbent" a.id "a" b.id "b" c.id "c" d.id "d"}
            wide (space.commit policy-source)
            narrow (narrow-policy space wide))
      (defn invoke [rev task]
        (rev (fn [choice] (get (get tasks task) choice))))
      (defn evaluate [rev task]
        (.append trace [(get labels rev.id) task])
        (invoke rev task))
      (space.authorize "production" "answer" "stock-task/v1" (fn [rev] (= (invoke rev 2) 5)))
      (space.activate "production" incumbent None)
      (yield [space incumbent pool wide narrow evaluate trace]))))

(defclass FixturePreflight [unittest.TestCase]
  (defn test_stored_population_and_skill_contract [self]
    (with [fixture (population)]
      (setv [space incumbent pool wide narrow evaluate trace] fixture
            [a duplicate b c d listed-incumbent] pool)
      (self.assertEqual (. (space.active "production" "answer") id) incumbent.id)
      (self.assertIsNot a duplicate)
      (self.assertEqual a.id duplicate.id)
      (self.assertNotEqual wide.id narrow.id)
      (self.assertEqual (wide [] None None None) [])
      (self.assertEqual (narrow [] None None None) [])
      (self.assertEqual (lfor rev [a b c] (evaluate rev 0)) [9 9 9])
      (with [_ (self.assertRaises IndexError)]
        (evaluate d 0))
      (self.assertEqual (lfor rev [a b] (evaluate rev 1)) [1 10])
      (self.assertEqual (lfor rev [incumbent a b] (evaluate rev 2)) [5 6 9])
      (self.assertEqual trace [["a" 0] ["b" 0] ["c" 0] ["d" 0] ["a" 1] ["b" 1] ["incumbent" 2] ["a" 2] ["b" 2]]))))

(defclass PopulationRace [unittest.TestCase]
  (defn test_top_k_scores_once_and_keeps_stable_ties [self]
    (setv top-k (getattr prog_search "top_k" None))
    (self.assertTrue (callable top-k) "prog_search must expose top-k(candidates, score, k)")
    (setv first-row ["first" 7] rejected ["rejected" None]
          tied ["tied" 7] higher ["higher" 8]
          rows [first-row rejected tied higher] seen [])
    (defn score [row]
      (.append seen row)
      (get row 1))
    (self.assertEqual (top-k rows score 2) [higher first-row])
    (self.assertEqual seen rows)
    (.clear seen)
    (self.assertEqual (top-k rows score 4) [higher first-row tied])
    (self.assertEqual seen rows))

  (defn test_checked_race_shares_allowance_and_leaves_deployment_unchanged [self]
    (setv race (getattr prog_search "population_race" None))
    (self.assertTrue (callable race) "prog_search must expose population-race")
    (with [fixture (population)]
      (setv [space incumbent pool wide narrow evaluate trace] fixture
            a (get pool 0) b (get pool 2)
            first-round [["a" 0] ["b" 0] ["c" 0] ["d" 0]]
            wide-search (+ first-round [["a" 1] ["b" 1]]))
      (defn check [policy fresh allowance expected expected-trace]
        (.clear trace)
        (setv retained (race incumbent pool policy [0] [1] [fresh] evaluate allowance))
        (self.assertEqual trace expected-trace)
        (self.assertIsInstance retained Revision)
        (self.assertEqual retained.id expected.id)
        (setv active (space.active "production" "answer"))
        (self.assertIsNotNone active)
        (self.assertEqual active.id incumbent.id))
      ;; The first-round tie admits a and b in pool order, not c. The failed d call still costs one.
      (check wide 2 8 b (+ wide-search [["incumbent" 2] ["b" 2]]))
      (check narrow 2 8 a (+ first-round [["a" 1] ["incumbent" 2] ["a" 2]]))
      ;; A held-out tie, a held-out failure, and a denied final call each retain the incumbent.
      (check wide 3 8 incumbent (+ wide-search [["incumbent" 3] ["b" 3]]))
      (check wide 4 8 incumbent (+ wide-search [["incumbent" 4] ["b" 4]]))
      (check wide 2 7 incumbent (+ wide-search [["incumbent" 2]])))))
