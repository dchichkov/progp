(import re unittest hy)
(import test_context_batch_history [batch-form delivered-excerpts done expected-excerpt pins prompt-body read-form recorded-ask])

(defn scenarios []
  (setv first-pin (get pins 0)
        others (cut pins 1 None)
        one (read-form first-pin)
        three (batch-form others))
  [["single then batch" [one three done]
    [[4 True] [3 True] [0 True]] pins]
   ["batch then single" [three one done]
    [[4 True] [1 True] [0 True]] (+ others [first-pin])]
   ["duplicate then work inspection"
    [(batch-form [first-pin first-pin]) "(inspect (step))" one three done]
    [[4 True] [4 True] [4 False] [3 False] [0 False]] pins]])

(defn conversation [case replies]
  (setv [answer prompts] (recorded-ask case replies))
  (case.assertEqual answer (hy.read done))
  (case.assertEqual (len prompts) (len replies)
                    "The terminal reply must end the stage without another provider call.")
  [prompts (lfor prompt prompts (prompt-body prompt))])

(defclass FixturePreflight [unittest.TestCase]
  (defn test_recorded_conversations_use_the_existing_read_and_work_contract [self]
    (for [[name replies _ coordinates] (scenarios)]
      (with [(self.subTest :scenario name)]
        (setv [_ bodies] (conversation self replies))
        (when (= name "duplicate then work inspection")
          (setv correction (get bodies 1))
          (self.assertIn "context_read_error" correction)
          (self.assertEqual (delivered-excerpts correction) [])
          (self.assertIn "work" (get bodies 2)))
        (self.assertIn (expected-excerpt (get coordinates -1))
                       (delivered-excerpts (get bodies -1)))))))

(defn assert-allowance [case prompt excerpts work]
  (setv forms (re.findall r"\(read-allowance(?=\s|\))[^()]*\)" prompt))
  (case.assertEqual (len forms) 1
                    "Each ordinary provider prompt must contain one (read-allowance :excerpts N :work True-or-False) form.")
  (case.assertEqual (.split (cut (get forms 0) 1 -1))
                    ["read-allowance" ":excerpts" (str excerpts) ":work" (str work)]))

(defclass StageReadAllowanceTest [unittest.TestCase]
  (defn test_provider_sees_remaining_allowances_and_can_finish_at_zero [self]
    (for [[name replies states coordinates] (scenarios)]
      (with [(self.subTest :scenario name)]
        (setv [prompts bodies] (conversation self replies))
        (for [[index [excerpts work]] (enumerate states)]
          (with [(self.subTest :provider-call (+ index 1))]
            (assert-allowance self (get prompts index) excerpts work)))
        (self.assertEqual (delivered-excerpts (get bodies -1))
                          (lfor pin coordinates (expected-excerpt pin))
                          "The zero-allowance prompt must retain all four pinned excerpts in request order.")
        (self.assertRegex (get prompts -1)
          r"(?is)\b(?:no (?:more )?|zero |0 )(?:(?:pinned|source) )*excerpts?\s+(?:remain(?:ing)?|left)\b.{0,120}?\breturn (?:the |your )?stage (?:reply|response)\b")))))
