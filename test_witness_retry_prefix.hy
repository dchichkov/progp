(import json unittest project_agent)
(import os.path [commonprefix])
(import unittest.mock [patch])
(import project_fixture [replay])
(import test_witness_retry_amendment [assert-published assert-red-before-edit claim diagnostic original product review trial])

(defn recorded-repair [case]
  (setv lines (.splitlines original)
        line (max (lfor item lines :if (.strip item) item) :key len)
        start (+ 1 (.index lines line))
        read-request `(context-read "sources" "fixture_subject.hy" ~start 1)
        plan `(milestone ~claim ["fixture_subject.hy"] "Keep the reader pinned to the tracked document.")
        edit `(edits (replace "fixture_subject.hy" ~original ~product))
        excerpt-provider (replay plan read-request edit review)
        experiment project_agent.experiment
        wire [])
  (defn run-experiment [root base documents goal provider out #** options]
    (defn record [policy prompt]
      (.append wire [policy prompt])
      (if (= (len wire) 2)
        (do
          (excerpt-provider #* (get wire 0))
          (excerpt-provider policy prompt))
        (provider policy prompt)))
    (experiment root base documents goal record out #** options))
  ;; Change only the recorded provider's first witness reply. The shared trial
  ;; still runs the real checked coder and its opt-in fixture CI.
  (with [(patch "project_agent.experiment" :side-effect run-experiment)]
    (setv run (trial case "amend")))
  (assert-published case run (assert-red-before-edit case run))
  (setv [delivered retry] (get run "prompts"))
  (.assertEqual case (cut (lfor request wire (get request 1)) 2 4) [delivered retry])
  (setv initial (.encode (get wire 1 1) "utf-8")
        delivered (.encode delivered "utf-8")
        retry (.encode retry "utf-8")
        payload (.strip line)
        variants [(.encode payload "utf-8")
                  (.encode (cut (json.dumps payload :ensure_ascii False) 1 -1) "utf-8")]
        marker (next (gfor item variants :if (> (.count delivered item) (.count initial item)) item) None))
  (.assertIsNotNone case marker "The pinned one-line fixture excerpt must reach the provider before preflight.")
  [initial delivered retry marker])

(defclass FixturePreflight [unittest.TestCase]
  (defn test_recorded_read_and_amendment_can_complete_a_repair [self]
    (recorded-repair self)))

(defclass WitnessRetryPrefix [unittest.TestCase]
  (defn test_preflight_diagnostic_follows_the_unchanged_excerpt_prefix [self]
    (setv [initial delivered retry marker] (recorded-repair self)
          through-excerpt (+ (.rfind delivered marker) (len marker))
          shared (len (commonprefix [delivered retry]))
          message (.encode diagnostic "utf-8"))
    (.assertGreaterEqual self shared through-excerpt
      f"Retry preserved {shared} rendered UTF-8 bytes; the delivered excerpt ends at byte {through-excerpt}.")
    ;; Count the delivered copy separately from any inline copy in sources.
    (.assertEqual self (.count delivered marker) (+ 1 (.count initial marker)))
    (.assertEqual self (.count retry marker) (.count delivered marker)
      "The retry must not duplicate the delivered fixture excerpt.")
    (.assertNotIn self message delivered)
    (.assertGreaterEqual self (.find retry message) through-excerpt
      "The new preflight diagnostic must follow the preserved excerpt.")))
