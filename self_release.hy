(import contextlib [closing])
(import releases [open-store commit! pin version revision evidence])
(import median_release [ship-median])
(import parallel [median-goal])

(setv upgrading-median
  '(do
     (ci! self)
     (let [next (revise! self '(max (min left middle) (min (max left middle) right)))]
       (do (ci! next) (deploy! next)))
     (max (min left middle) (max (min left right) (min middle right)))))

(defn demo []
  (with [store (closing (open-store ":memory:"))]
    (setv original (commit! store median-goal upgrading-median))
    (ship-median store original None)
    (setv running (pin store "local" "median"))
    (print f"Initial CI passed; active revision {(cut original 0 12)}")
    (print "Call on the original revision returned" (running 9 1 5))
    (setv active (version store "local" "median") child (revision store active))
    (print f"Child {(cut active 0 12)} of {(cut (get child :parent) 0 12)}")
    (for [group (get (evidence store active) 0 :groups)]
      (print (get group "group") (get group "cases") "cases," (len (get group "failures")) "failures"))
    (print "Next call uses" (get child :source) "and returns" ((pin store "local" "median") 9 1 5))))

(when (= __name__ "__main__") (demo))
