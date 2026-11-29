"Run with hy population_race_demo.hy. All scores are deterministic stock-task evidence."
(import os tempfile)
(import contextlib [closing])
(import pathlib [Path])
(import releases)
(import prog_search [population-race])
(import prog_store [Space])

(defn demo []
  (with [directory (tempfile.TemporaryDirectory)
         db (closing (releases.open-store (os.path.join directory "population.sqlite3")))]
    (setv space (Space db {})
          observations [[0 9 9 9] [0 1 10 99] [5 6 9 99]]
          trace [])
    ;; The revisions choose slots; only the host sees the task's scores.
    (defn answer [slot [parent None]]
      (space.load (. (space.commit f"(defprog answer [observe] (observe {slot}))" parent) id)))
    (setv incumbent (answer 0)
          challengers (lfor slot (range 1 5) (answer slot incumbent))
          pool (+ challengers [(space.load (. (get challengers 0) id)) incumbent])
          labels (dfor [slot rev] (enumerate (+ [incumbent] challengers)) rev.id slot)
          source (.read-text (.with-name (Path __file__) "population-race.arti") :encoding "utf-8")
          policy (space.load (. (space.commit source) id)))
    (defn evaluate [rev task]
      (.append trace [(get labels rev.id) task])
      (rev (fn [slot] (get (get observations task) slot))))
    (setv retained (population-race incumbent pool policy [0] [1] [2] evaluate 8))
    (print "Skill calls (revision slot, task):" trace)
    (print "Retained revision slot:" (get labels retained.id))))

(when (= __name__ "__main__")
  (demo))
