(import operator unittest)
(import prog_eval)

(defclass ClosureSourceTests [unittest.TestCase]
  (defn require-closure-source [self]
    (setv render-closure (getattr prog_eval "closure_source" None))
    (.assertTrue self (callable render-closure) "prog_eval must expose closure-source")
    render-closure)

  (defn call-ok [self f #* args]
    (try
      (f #* args)
      (except [err Exception]
        (.fail self (.format "Unexpected exception: {!r}" err)))))

  (defn compile-source [self source caps]
    (.assertIsInstance self source str)
    (self.call-ok prog_eval.compile-prog (self.call-ok prog_eval.read-prog source) caps))

  (defn test_make_adder_round_trips_independent_captures [self]
    (setv render-closure (self.require-closure-source)
          make-adder (self.compile-source
            "(defprog make-adder [offset unused-opaque-sentinel] (fn [x] (+ x offset)))"
            {"+" operator.add}))
    (for [offset [7 -4]]
      (with [(.subTest self :offset offset)]
        (setv original (self.call-ok make-adder offset (object))
              source (self.call-ok render-closure original)
              restored (self.compile-source source {"+" operator.add})
              rebound (self.compile-source source {"+" operator.sub}))
        (.assertNotIn self "unused-opaque-sentinel" source)
        (for [x [-9 0 13]]
          (setv expected (self.call-ok original x))
          (.assertEqual self expected (+ x offset))
          (.assertEqual self (self.call-ok restored x) expected)
          (.assertEqual self (self.call-ok rebound x) (- x offset))))))

  (defn test_string_capture_respects_parameter_shadowing [self]
    (setv render-closure (self.require-closure-source)
          make-label (self.compile-source
            "(defprog make-label [prefix value] (fn [value] (concat prefix value)))"
            {"concat" operator.add})
          prefix "label \"A\": "
          original (self.call-ok make-label prefix (object))
          restored (self.compile-source (self.call-ok render-closure original) {"concat" operator.add}))
    (for [value ["" "ready"]]
      (setv expected (self.call-ok original value))
      (.assertEqual self expected (+ prefix value))
      (.assertEqual self (self.call-ok restored value) expected)))

  (defn test_referenced_opaque_capture_is_rejected [self]
    (setv render-closure (self.require-closure-source)
          make-getter (self.compile-source "(defprog make-getter [item] (fn [] item))" {})
          opaque (object)
          getter (self.call-ok make-getter opaque))
    (.assertIs self (self.call-ok getter) opaque)
    (try
      (render-closure getter)
      (except [err Exception]
        (.assertIsInstance self err #(TypeError ValueError)))
      (else
        (.fail self "closure-source accepted a referenced opaque capture"))))

  (defn test_export_retains_captures_used_only_by_a_grandchild [self]
    (setv caps {"+" operator.add}
          make (self.compile-source
            "(defprog make [x] (let [saved (fn [a] (fn [b] (fn [c] (+ x (+ a (+ b c)))))) x 90] saved))"
            caps)
          outer (make 7)
          restored (self.compile-source (prog_eval.closure-source outer) caps))
    (for [f [outer restored]]
      (.assertEqual self (((f 2) 3) 5) 17))
    (with [(.assertRaisesRegex self ValueError "shadow")]
      (prog_eval.closure-source outer "+")))

  (defn test_nested_closures_distinguish_capabilities_from_shadowing_lets [self]
    (setv caps {"op" operator.add}
          make-pair (self.compile-source
            "(defprog make-pair [] (let [first (fn [x] (op x 2)) op (fn [x y] x)] [first (fn [x] (op x 2))]))"
            caps)
          [before after] (make-pair))
    (setv (get caps "op") operator.sub)
    (.assertEqual self (before 5) 7)
    (.assertEqual self (after 5) 5)
    (with [(.assertRaisesRegex self ValueError "shadow")]
      (prog_eval.closure-source before "op"))))
