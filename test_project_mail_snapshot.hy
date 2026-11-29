(import hy subprocess unittest)
(import contextlib [closing])
(import pathlib [Path])
(import tempfile [TemporaryDirectory])
(import unittest.mock [patch])
(import identity [acting open-inbox principal private-mail])
(import mail_store [prepare-turn! send!])
(import project_agent [experiment])
(import project_fixture [check-fixture])

(setv correction "live-correction-use-the-pinned-value-7d31"
      elsewhere "private-to-the-other-agent-448b"
      seed "mail-before-planning-64ac"
      source-marker "pinned-source-92fe"
      doc-marker "pinned-document-ec82"
      stop "fixture-recorded-both-acceptance-requests")

(defn git [root #* args]
  (.strip (subprocess.check-output ["git" "-C" (str root) #* args] :text True :stderr subprocess.STDOUT)))

(defn deliver [author recipient event body]
  (with [_ (acting author) db (closing (open-inbox author))]
    (with [db]
      (send! db event author.address recipient.address (hy.read (+ "(observation \"" body "\")"))))))

(defn strings [value]
  (cond
    (isinstance value str) [value]
    (isinstance value dict) (strings (list (.values value)))
    (isinstance value #(list tuple)) (lfor part value s (strings part) s)
    True []))

(defn exercise [case folder]
  (setv root (/ folder "repo") mailbox (/ folder "mail"))
  (.mkdir root)
  (git root "init" "--quiet")
  (.write-text (/ root "README.md") (+ doc-marker "\n"))
  (.write-text (/ root "observation_value.hy") (+ "(defn value [] \"" source-marker "\")\n"))
  (.write-text (/ root "test_observation_smoke.hy")
    (+ "(import unittest)\n(import observation_value [value])\n"
       "(defclass Smoke [unittest.TestCase]\n"
       "  (defn test_pinned_value [self] (.assertEqual self (value) \"" source-marker "\")))\n"))
  (git root "add" ".")
  (git root "-c" "user.name=Fixture" "-c" "user.email=fixture@progp.test" "commit" "--quiet" "-m" "Pin observation fixture")
  (setv base (git root "rev-parse" "HEAD"))
  (.write-text (/ root "README.md") "dirty-document-do-not-read\n")
  (.write-text (/ root "observation_value.hy") "(defn value [] \"dirty-source-do-not-read\")\n")
  (setv planning None sent False requests [] renders [])

  (defn invoke [#* args #** kwargs]
    (nonlocal planning sent)
    (setv parts (strings [args kwargs]) request (.join "\n" parts))
    (if (is planning None)
      (do (setv planning request)
          ;; Commit the correction between the planning snapshot and the next ask.
          (deliver other coder "live-correction" correction)
          (deliver other other "other-inbox" elsewhere)
          (setv sent True)
          {"source" "(milestone \"Keep the pinned fixture value\" [\"observation_value.hy\"] \"Check the next observation\")" "fixture" True})
      (do
        (setv stage (next (gfor part parts :if (in "Return (acceptance" part) part) ""))
        (.append requests #(sent request (get (.partition stage "\n{") 0)))
        (if (= (len requests) 1)
          (do (deliver other coder "during-excerpt" "second-private-correction-8c71")
              {"source" "(context-read \"sources\" \"observation_value.hy\" 1 1)" "fixture" True})
          (raise (RuntimeError stop))))))

  (defn render [notices]
    (.append renders (repr notices))
    (+ "fixture-turn-prompt: " (get renders -1)))

  (with [_ (patch "identity.state_directory" :return-value mailbox)
         _ (patch "project_agent.check_project" :side-effect check-fixture)]
    (setv coder (principal "observation-coder@progp.test")
          other (principal "observation-sender@progp.test"))
    (deliver other coder "before-planning" seed)
    (.assertIn case seed (repr (private-mail coder)))
    (with [db (closing (open-inbox coder))]
      (setv frozen (prepare-turn! db "already-prepared" coder.address render)))
    (.assertEqual case (len renders) 1)
    (.assertIn case seed (get renders 0))

    (setv report None)
    (try
      (setv report (experiment root base ["README.md"] "Observe a correction after planning" invoke
                               (/ folder "run") :actor coder :backend "fixture"))
      (except [error RuntimeError]
        (when (!= (str error) stop) (raise))))
    (.assertIn case "Return (milestone" (or planning "") (str report))
    (.assertNotIn case correction planning)
    (.assertEqual case (len requests) 2 (str report))
    (setv [[sent-before first-request prefix] [_ second-request second-prefix]] requests)
    (.assertTrue case sent-before "The correction must be committed before the first post-plan provider call")
    (.assertTrue case prefix "Expected an acceptance-stage request after planning")
    (.assertEqual case prefix second-prefix)
    (.assertIn case doc-marker first-request)
    (.assertIn case source-marker second-request "The source excerpt must come from the pinned commit")
    (for [request [first-request second-request]]
      (.assertNotIn case "dirty-document-do-not-read" request)
      (.assertNotIn case "dirty-source-do-not-read" request))

    (.assertIn case correction (repr (private-mail coder)))
    (.assertIn case elsewhere (repr (private-mail other)))
    (with [db (closing (open-inbox coder))]
      (.assertEqual case (prepare-turn! db "already-prepared" coder.address render) frozen)
      (.assertEqual case (len renders) 1 "Retry must reuse the frozen prompt without rendering")
      (prepare-turn! db "fresh-delivery" coder.address render))
    (.assertEqual case (len renders) 2)
    (.assertIn case correction (get renders -1) "Observing project context must not consume pending delivery")
    (.assertNotIn case seed (get renders -1) "A prepared notice must not be delivered again")
    (.assertNotIn case elsewhere (get renders -1)))
  [first-request second-request])

(defclass FixturePreflight [unittest.TestCase]
  (defn test_pinned_run_and_mail_fixture [self]
    (with [folder (TemporaryDirectory)]
      (exercise self (Path folder)) None)))

(defclass ProjectMailSnapshot [unittest.TestCase]
  (defn test_next_model_request_sees_only_the_coders_new_mail [self]
    (with [folder (TemporaryDirectory)]
      (setv [first-request second-request] (exercise self (Path folder)))
      (.assertIn self correction first-request "The first model request after planning omitted the coder's newly committed private correction")
      (.assertNotIn self "second-private-correction-8c71" first-request)
      (.assertIn self "second-private-correction-8c71" second-request "The next model call in the same stage must see its newly arrived mail")
      (for [request [first-request second-request]]
        (.assertNotIn self elsewhere request "The coder's context must not expose another identity's private mail")))))
