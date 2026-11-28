import argparse
import json
import os
from pathlib import Path
from urllib.error import HTTPError, URLError
from urllib.request import Request, urlopen


def read_reply(result):
    items = [item for item in result.get("output", []) if item.get("type") != "reasoning"]
    if result.get("status") == "completed" and len(items) == 1 and items[0].get("type") == "message":
        parts = items[0].get("content", [])
        if len(parts) == 1 and parts[0].get("type") == "output_text":
            return {"source": parts[0]["text"].strip()}
    return {"error": "Expected one complete assistant text reply containing an Articoder form."}


def sol_client(key, *, prompt_limit=4096, output_limit=1024):
    def invoke(policy, prompt):
        limit = 98304 if policy.get("document_context") else prompt_limit
        if len(prompt.encode()) > limit:
            raise RuntimeError(f"Prompt exceeds the experiment's {limit}-byte limit.")
        payload = {
            "instructions": "Emit exactly one Articoder expression in the supplied grammar. Return bare Lisp source.",
            "tools": [], "tool_choice": "none", "text": {"format": {"type": "text"}},
            "model": policy["model"], "service_tier": policy["tier"],
            "reasoning": {"effort": policy["effort"]}, "prompt_cache_key": policy["cache_key"],
            "input": prompt, "store": False, "max_output_tokens": output_limit,
        }
        request = Request(
            "https://api.openai.com/v1/responses", data=json.dumps(payload).encode(),
            headers={"Authorization": f"Bearer {key}", "Content-Type": "application/json"},
            method="POST",
        )
        try:
            with urlopen(request, timeout=90) as response:
                result = json.load(response)
        except HTTPError as error:
            return {"error": f"OpenAI HTTP {error.code} ({error.reason})"}
        except (URLError, TimeoutError) as error:
            return {"error": f"OpenAI connection failed: {error}"}
        call = {name: result.get(name) for name in ("model", "service_tier", "usage", "id")}
        return {**call, **read_reply(result)}

    return invoke


def backend_options(parser, *, allow_subscription=False):
    mode = parser.add_mutually_exclusive_group()
    mode.add_argument("--key-file", type=Path, help="read the OpenAI API key from this file")
    parser.set_defaults(backend="subscription" if allow_subscription else "api")
    if allow_subscription:
        mode.add_argument("--subscription", dest="backend", action="store_const", const="subscription",
                          help="use the Codex CLI ChatGPT sign-in (default)")
        mode.add_argument("--api-key", dest="backend", action="store_const", const="api",
                          help="use the OpenAI Responses API with OPENAI_API_KEY")
    return mode


def live_client(args, *, prompt_limit=4096, output_limit=1024):
    if args.backend == "subscription" and args.key_file is None:
        from subscription import subscription_client
        return "subscription", subscription_client(prompt_limit=prompt_limit)

    try:
        key = args.key_file.read_text().strip() if args.key_file else os.getenv("OPENAI_API_KEY")
    except OSError as error:
        raise RuntimeError(f"Cannot read key file: {error.strerror}") from error
    if not key:
        raise RuntimeError("Set OPENAI_API_KEY or pass --key-file PATH to call Sol.")
    return "api", sol_client(key, prompt_limit=prompt_limit, output_limit=output_limit)


def run_demo(run, description, fixture, *, allow_subscription=False):
    parser = argparse.ArgumentParser(description=description)
    mode = backend_options(parser, allow_subscription=allow_subscription)
    mode.add_argument("--fixture", action="store_true", help="use a fixed repair for an offline check")
    args = parser.parse_args()
    if args.fixture:
        print("Offline fixture")

        def invoke(policy, prompt):
            source = fixture(policy, prompt) if callable(fixture) else fixture
            return {"source": source, "fixture": True}
    else:
        try:
            backend, invoke = live_client(args)
        except RuntimeError as error:
            parser.error(str(error))
        print("Live repair using ChatGPT subscription" if backend == "subscription" else "Live Sol repair", flush=True)
    try:
        run(invoke)
    except RuntimeError as error:
        raise SystemExit(str(error)) from None
