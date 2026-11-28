"""Generate Articoder proposals with a locally signed-in Codex CLI."""
import json
import os
from pathlib import Path
import subprocess
import tempfile
from activity import transport_event


def codex_events(output):
    events = []
    for line in output.splitlines():
        try:
            event = json.loads(line)
        except (json.JSONDecodeError, UnicodeDecodeError):
            transport_event("codex.invalid_json")
            events.append({"type": "invalid_json"})
            continue
        kind = event.get("type")
        fields = {key: event[key] for key in ("thread_id", "usage") if key in event}
        if "item" in event:
            item = event["item"]
            fields["item"] = {key: item[key] for key in ("type", "id") if key in item}
            if item.get("type") == "agent_message":
                fields["item"]["text"] = item.get("text")
        if kind in ("error", "turn.failed"):
            fields["message"] = event.get("message") or (event.get("error") or {}).get("message")
        transport_event("codex." + str(kind), **fields)
        events.append(event)
    return events


def subscription_client(*, prompt_limit=4096):
    env = os.environ.copy()
    for key in ("CODEX_API_KEY", "OPENAI_API_KEY", "CODEX_ACCESS_TOKEN",
                "OPENAI_BASE_URL", "OPENAI_API_BASE"):
        env.pop(key, None)
    try:
        status = subprocess.run(["codex", "login", "status"], env=env, capture_output=True,
                                text=True, timeout=10)
    except (OSError, subprocess.TimeoutExpired) as error:
        raise RuntimeError(f"Cannot check Codex sign-in: {error}") from error
    if status.returncode or "logged in using chatgpt" not in (status.stdout + status.stderr).lower():
        raise RuntimeError("Sign in with ChatGPT using 'codex login', then retry --subscription.")

    instructions = Path(__file__).resolve().with_name("proposal-instructions.txt")

    def invoke(policy, prompt):
        limit = 98304 if policy.get("document_context") else prompt_limit
        if len(prompt.encode()) > limit:
            raise RuntimeError(f"Prompt exceeds the experiment's {limit}-byte limit.")
        args = ["codex", "exec", "--ephemeral", "--ignore-user-config", "--skip-git-repo-check",
                "--sandbox", "read-only", "--disable", "shell_tool", "--json",
                "--disable", "apps", "--disable", "plugins", "-c", "skills.bundled.enabled=false",
                "-c", "model_instructions_file=" + json.dumps(str(instructions)),
                "-c", 'model_provider="openai"', "-c", 'forced_login_method="chatgpt"',
                "-c", 'web_search="disabled"', "-c", "model_reasoning_effort=" + json.dumps(policy["effort"]),
                "--model", policy["model"], "-"]
        try:
            with tempfile.TemporaryDirectory(prefix="articoder-proposal-") as workdir:
                transport_event("codex.request", args=args, instructions=instructions.read_text())
                run = subprocess.run(args, cwd=workdir, env=env, input=prompt,
                                     capture_output=True, text=True, timeout=90)
        except subprocess.TimeoutExpired as error:
            codex_events(error.stdout or "")
            transport_event("codex.timeout", seconds=error.timeout)
            raise RuntimeError(f"Codex subscription request timed out after {error.timeout}s.") from error
        except OSError as error:
            raise RuntimeError(f"Codex subscription request failed: {error}") from error

        messages = []
        completed = False
        error = None
        events = codex_events(run.stdout)
        transport_event("codex.exit", code=run.returncode)
        usage = next((dict(e["usage"]) for e in reversed(events) if e.get("usage")), {})
        if "cached_input_tokens" in usage:
            usage["input_tokens_details"] = {"cached_tokens": usage["cached_input_tokens"]}
        receipt = {"subscription": True, "usage": usage}
        for event in events:
            if event.get("type") == "invalid_json":
                return {**receipt, "error": "Codex returned invalid JSON in its event stream."}
            kind = event.get("type")
            if kind == "item.completed":
                item = event["item"]
                if item["type"] == "agent_message":
                    messages.append(item["text"].strip())
                elif item["type"] != "reasoning":
                    return {**receipt, "error": "Expected a text-only proposal from Codex."}
            elif kind == "turn.completed":
                completed = True
            elif kind == "turn.failed":
                error = event.get("error", {}).get("message")
            elif kind == "error":
                error = event.get("message")
        if run.returncode or not completed:
            diagnostics = run.stderr.strip().splitlines()
            message = error or (diagnostics[-1] if diagnostics else "No completion event received.")
            return {**receipt, "error": f"Codex subscription request failed (exit {run.returncode}): {message}"}
        if len(messages) != 1 or not messages[0]:
            return {**receipt, "error": "Expected one complete assistant reply containing an Articoder form."}
        return {**receipt, "source": messages[0]}

    return invoke
