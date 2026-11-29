import json
from pathlib import Path
import sqlite3
import tempfile
import unittest

import hy
import coder_context as ctx
from audit import Journal
from mail_store import open_mail
from project_agent import ProjectContextError, ask, summarize_context


def run_with(invoke, **options):
    return {hy.models.Keyword(k): v for k, v in
            {"invoke": invoke, "report": {"requests": []}, **options}.items()}


class CoderContextTest(unittest.TestCase):
    def test_pushback_precedes_payload_and_binds_exact_view(self):
        payload = {"goal": "Change a value", "sources": {"code.hy": "private-source" * 3000}}
        for decision in ("confirm", "compact", "cancel", "stale"):
            with self.subTest(decision=decision), tempfile.TemporaryDirectory() as directory:
                sent = []
                def backend(policy, prompt):
                    body = json.loads(prompt.split("\n", 2)[2])
                    sent.append(prompt)
                    if len(sent) == 1:
                        self.assertNotIn("private-source", prompt)
                        with sqlite3.connect(path) as db:
                            info = ctx.run_profile(db)
                            self.assertEqual(info["context-check"]["calls"], 1)
                            self.assertEqual(ctx.inspect(ctx.load(db, body["ref"]), "sources")["value"],
                                             payload["sources"])
                        choices = {"confirm": f'(confirm "{body["ref"]}")',
                                   "compact": '(compact ["sources"])', "cancel": "(cancel)",
                                   "stale": '(confirm "different")'}
                        source = choices[decision]
                    else:
                        source = "(done)"
                    return {"source": source, "fixture": True, "usage": {"input_tokens": 1234,
                            "output_tokens": 8, "cached_input_tokens": 25}}

                path = Path(directory) / "activity.sqlite3"
                run = run_with(Journal(backend, path, "fixture"))
                if decision in ("cancel", "stale"):
                    with self.assertRaises(ProjectContextError):
                        ask(run, "edit", "Return (done).", payload)
                    self.assertEqual(len(sent), 1)
                    continue
                self.assertEqual(ask(run, "edit", "Return (done).", payload), hy.read("(done)"))
                self.assertEqual(len(sent), 2)
                self.assertEqual("private-source" in sent[1], decision == "confirm")
                receipt = run[hy.models.Keyword("report")]["requests"][-1]
                with sqlite3.connect(path) as db:
                    p = ctx.call_profile(db, receipt["activity_id"])
                    self.assertEqual(p["observed"]["cached_input"], 25)
                    self.assertEqual(p["bytes"], sum(f["bytes"] for f in p["fields"]))
                    self.assertEqual(p["bytes"], len(sent[1].encode()))
                    saved = ctx.load(db, p["ref"])
                    self.assertEqual(ctx.render(saved), sent[1])
                    self.assertEqual(ctx.expand(saved, "sources").field("sources").view,
                                     ctx.encode(payload["sources"]))
                    self.assertEqual(p["confirmed_ref"], p["ref"] if decision == "confirm" else None)
                    self.assertEqual(ctx.run_profile(db)["context-check"]["observed"]["input"]["tokens"], 1234)

    def test_compacted_view_above_soft_limit_needs_its_own_confirmation(self):
        profiles = []
        def backend(policy, prompt):
            body = json.loads(prompt.split("\n", 2)[2])
            if "compactable" in body:
                profiles.append(body)
                source = ('(compact ["documents"])' if len(profiles) == 1
                          else f'(confirm "{body["ref"]}")')
            else:
                source = "(done)"
            return {"source": source, "fixture": True}
        run = run_with(backend, **{"confirm-tokens": 5000})
        ask(run, "test", "Return (done).", {"documents": {"README.md": "doc" * 2000},
                                            "sources": {"value.hy": "code" * 4000}})
        before, after = profiles
        self.assertNotEqual(before["ref"], after["ref"])
        self.assertEqual(after["compactable"], [])
        receipt = run[hy.models.Keyword("report")]["requests"][-1]["context"]
        self.assertEqual(receipt["confirmed_ref"], after["ref"])

    def test_summary_handoff_and_retrieval(self):
        called = []
        def backend(policy, prompt):
            called.append(prompt)
            return {"source": '(summary "Repair the with binding.")', "fixture": True}
        run = run_with(backend)
        raw = ctx.context("private prefix", "contract", {"test_error": "Failed with binding",
                                                        "other_chat": "private dialogue"})
        evidence = ctx.select(raw, ["test_error"])
        handoff = summarize_context(run, evidence, "review", 64)
        self.assertEqual(ctx.ref(handoff), ctx.ref(summarize_context(run, evidence, "review", 64)))
        self.assertEqual(len(called), 1)
        self.assertNotIn("private dialogue", called[0])
        db = open_mail(":memory:", "test")
        self.addCleanup(db.close)
        with db:
            full = ctx.deliver(db, "a", "coder", "reviewer", handoff)
            self.assertEqual(full, ctx.deliver(db, "a", "coder", "reviewer", handoff))
            brief = ctx.deliver(db, "b", "coder", "reader", handoff, summary_only=True)
        received = ctx.receive(db, "reviewer", full)
        self.assertEqual(ctx.read(received, "test_error")["text"], "Failed with binding")
        self.assertEqual(ctx.ref(received), ctx.ref(handoff))
        self.assertNotIn("private dialogue", ctx.render(received))
        with self.assertRaises(ValueError):
            ctx.receive(db, "reader", full)
        with self.assertRaises(ValueError):
            ctx.expand(ctx.receive(db, "reader", brief), "test_error")
        self.assertNotIn("source", ctx.inspect(ctx.receive(db, "reader", brief), "summary")["value"])

    def test_model_reads_pinned_original_after_compaction(self):
        prompts = []
        def backend(policy, prompt):
            prompts.append(json.loads(prompt.split("\n", 2)[2]))
            return {"fixture": True, "source": ('(context-read "sources" "x.hy" 2 1)'
                                               if len(prompts) == 1 else "(done)")}
        ask(run_with(backend), "test", "Return (done).",
            {"sources": {"x.hy": "first\nactual original\nthird"}, "previous_test": "(a)"})
        self.assertNotIn("actual original", str(prompts[0]))
        self.assertEqual(prompts[1]["requested_excerpt"]["text"], "actual original")


    def test_excerpt_extends_the_view_selected_by_the_cost_check(self):
        evidence = {"sources": {"x.hy": "first line\n" + "bulk " * 8000}}
        replies = iter(['(compact ["sources"])', '(context-read "sources" "x.hy" 1 1)', '(done)'])
        prompts = []

        def backend(policy, prompt):
            prompts.append(json.loads(prompt.split("\n", 2)[2]))
            return {"fixture": True, "source": next(replies)}

        self.assertEqual(ask(run_with(backend), "edit", "Return (done).", evidence), hy.read("(done)"))
        check, compacted, extended = prompts
        self.assertIn("compactable", check)
        self.assertIn("sha256", compacted["sources"]["x.hy"])
        self.assertEqual(extended.pop("requested_excerpt")["text"], "first line")
        self.assertEqual(extended, compacted)

    def test_oversized_positive_excerpt_uses_one_bounded_read(self):
        prompts = []
        replies = iter(['(context-read "sources" "project_agent.hy" 1 107)', '(done)'])
        def provider(policy, prompt):
            prompts.append(json.loads(prompt.split("\n", 2)[2]))
            return {"fixture": True, "source": next(replies)}
        lines = [str(i) for i in range(1, 108)]
        result = ask(run_with(provider), "edit", "Return (done).",
                     {"sources": {"project_agent.hy": "\n".join(lines)}})
        self.assertEqual(result, hy.read("(done)"))
        excerpt = prompts[1]["requested_excerpt"]
        self.assertEqual(excerpt["text"].splitlines(), lines[:80])
        self.assertEqual(excerpt["remaining_reads"], 3)

    def test_edit_can_correct_the_recorded_invalid_range(self):
        run = run_with(None)
        replies = iter(['(compact ["sources"])', '(context-read "sources" "" 0 100000)',
                        '(context-read "sources" "" 1 80)', '(edits (create "x.hy" "(ok)"))'])
        prompts = []
        def backend(policy, prompt):
            prompts.append(json.loads(prompt.split("\n", 2)[2]))
            return {"fixture": True, "source": next(replies)}
        run[hy.models.Keyword("invoke")] = backend
        result = ask(run, "edit", "Return edits.", {"sources": {"file.hy": "source line\n" * 3800}})
        self.assertEqual(result, hy.read('(edits (create "x.hy" "(ok)"))'))
        check, edit, retry, resumed = prompts
        self.assertIn("compactable", check)
        self.assertIn("sha256", edit["sources"]["file.hy"])
        self.assertEqual(edit["sources"], retry["sources"])
        self.assertIn("1–80", retry["context_read_error"])
        self.assertIn("source line", resumed["requested_excerpt"]["text"])
        self.assertEqual(edit["sources"], resumed["sources"])
        run[hy.models.Keyword("invoke")] = lambda *_: {"fixture": True, "source": '(context-read "sources" "" 1 1)'}
        with self.assertRaisesRegex(ProjectContextError, "already used"):
            ask(run, "review", "Return review.", {"sources": {}})

    def test_edit_after_planning_can_read_a_numbered_definition_from_a_compact_view(self):
        text = "(defn answer-turn [message]\n  message)\n" + "; padding\n" * 4000
        prompts = []
        def backend(policy, prompt):
            body = json.loads(prompt.split("\n", 2)[2])
            prompts.append(body)
            if "compactable" in body:
                reply = '(compact ["sources"])'
            elif "requested_excerpt" not in body:
                line, signature = body["sources"]["chat_agent.hy"]["definitions"][0]
                self.assertEqual(signature, text.splitlines()[line-1])
                reply = f'(context-read "sources" "chat_agent.hy" {line} 2)'
            else:
                self.assertIn("  message)", body["requested_excerpt"]["text"])
                reply = "(done)"
            return {"source": reply, "fixture": True}
        run = run_with(backend, **{"context-read-used": True})
        for attempt in range(2):
            self.assertEqual(ask(run, "edit", "Return (done).", {"sources": {"chat_agent.hy": text}}),
                             hy.read("(done)"))
        self.assertEqual(len(prompts), 6)

    def test_acceptance_writer_can_read_a_second_page(self):
        prompts = []
        pages = iter(['(context-read "sources" "work.hy" 1 80)',
                      '(context-read "sources" "work.hy" 81 42)', '(done)'])
        def backend(_, prompt):
            prompts.append(json.loads(prompt.split("\n", 2)[2]))
            return {"source": next(pages), "fixture": True}
        ask(run_with(backend), "test", "Return (done).",
            {"sources": {"work.hy": "line\n" * 80 + "the implementation"}})
        self.assertEqual(prompts[-1]["previous_excerpts"][0]["start"], 1)
        self.assertEqual(prompts[-1]["requested_excerpt"]["text"], "the implementation")
        self.assertEqual(prompts[-1]["requested_excerpt"]["remaining_reads"], 2)

    def test_repeated_invalid_reads_stop_with_the_validation_error(self):
        replies = iter(['(context-read "sources" "missing" 1 1)', '(context-read "sources" "" 0 1)'])
        run = run_with(lambda *_: {"fixture": True, "source": next(replies)})
        with self.assertRaisesRegex(ProjectContextError, "after correction.*positive line"):
            ask(run, "edit", "Return edits.", {"sources": {"x.hy": "source"}})
        self.assertFalse(run.get(hy.models.Keyword("context-read-used")))
