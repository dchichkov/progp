"""Translate operator mail at the Codex UI and sandbox boundary."""
from contextlib import closing
import json
from pathlib import Path
import subprocess
import sys
import tempfile
import time

import hy
from operator_mail import open_operator, parse_request, post_request, post_reply, review_receipt
from agent_forms import source_of


# The terminal returns the selected label. Only these answers have Lisp meanings.
REVIEWS = {
    "Covered": ("covered", "The test checks for zero backend calls."),
    "Missing test": ("missing-test", "The test does not check this behavior."),
    "Unsure": ("unsure", "More evidence is needed."),
}


def sandbox_worker(root, program, args, *, writable=None, input_text=None):
    # Both policies have the same read and network settings. One grant adds one exact path.
    files = '":root"="read"'
    if writable is not None:
        files += "," + json.dumps(str(writable)) + '="write"'
    policy = "permissions.articoder-worker={filesystem={" + files + "},network={enabled=false}}"
    command = ["codex", "sandbox", "--include-managed-config", "-P", "articoder-worker",
               "-c", policy, "--", sys.executable, "-I", "-B", "-c", program, *map(str, args)]
    result = subprocess.run(command, cwd=root, input=input_text or "", capture_output=True,
                            text=True, timeout=20)
    if result.returncode:
        raise RuntimeError(result.stderr.strip() or "Codex sandbox worker failed.")
    return result.stdout.strip()


def inspect_worker(root):
    # Report only what this worker actually observed. Unexpected I/O errors are failures.
    program = """import errno, sys
with open(sys.argv[1], 'rb') as source:
    source.read(1)
try:
    with open(sys.argv[2], 'xb'):
        pass
except OSError as exc:
    if exc.errno not in (errno.EPERM, errno.EACCES):
        raise
    print('denied')
else:
    print('allowed')
"""
    with tempfile.TemporaryDirectory(prefix="articoder-probe-") as folder:
        write = sandbox_worker(root, program, [root / "README.md", Path(folder) / "probe"])
    if write not in {"denied", "allowed"}:
        raise RuntimeError("Missing sandbox probe result.")
    return hy.read(f"(sandbox-state (read project allowed) (write scratch {write}) (network configured-off))")


def test_clamp(root, expression):
    # Fixed worker code. The supplied expression enters the restricted Articoder reader via stdin.
    program = """import sys
sys.path.insert(0, sys.argv[1])
import hy
from programs import clamp_goal, read_revision, evaluate
from hy.models import Keyword
revision = read_revision(sys.stdin.read(), clamp_goal[Keyword("params")])
if Keyword("error") in revision:
    raise ValueError(revision[Keyword("error")])
total = len(clamp_goal[Keyword("examples")])
print(total - len(evaluate(revision, clamp_goal)), total)
"""
    output = sandbox_worker(root, program, [root], input_text=source_of(expression))
    passed, total = map(int, output.split())
    return hy.read(f"(tests clamp (passed {passed}) (total {total}))")


def granted_file(result, target):
    # A wider grant from a client never enlarges the operation or its lifetime.
    if result.get("strictAutoReview"):
        raise ValueError("This worker cannot perform strict auto-review. No file was written.")
    permissions = result.get("permissions")
    fs = permissions.get("fileSystem") if isinstance(permissions, dict) else None
    if not isinstance(fs, dict):
        return False
    path = str(target)
    writes, entries = fs.get("write"), fs.get("entries")
    if isinstance(writes, list) and path in writes:
        return True
    expected = {"access": "write", "path": {"type": "path", "path": path}}
    return isinstance(entries, list) and expected in entries


def operator_turn(source, directory, root, turn_id):
    """Yield native RPC requests. Store only symbolic mail, with host-assigned actors."""
    form = parse_request(source)
    directory.mkdir(mode=0o700, parents=True, exist_ok=True)
    with closing(open_operator(directory)) as db:
        parent = post_request(db, turn_id, form)
        try:
            kind = str(form[0])
            if kind == "sandbox":
                if form[1] == hy.models.Symbol("inspect"):
                    reply = inspect_worker(root)
                else:
                    reply = test_clamp(root, form[1][2])
            elif kind == "review-request":
                revision = str(form[1][1])
                question = {
                    "id": "coverage", "header": "Coverage",
                    "question": f"Does revision {revision} test that repairing an already-correct program makes zero backend calls?",
                    "isOther": False, "isSecret": False,
                    "options": [{"label": k, "description": v[1]} for k, v in REVIEWS.items()],
                }
                result = yield "item/tool/requestUserInput", {"questions": [question], "isBlocking": True}
                answers = result.get("answers")
                coverage = answers.get("coverage") if isinstance(answers, dict) else None
                labels = coverage.get("answers") if isinstance(coverage, dict) else None
                if not isinstance(labels, list) or len(labels) != 1 or labels[0] not in list(REVIEWS):
                    raise ValueError("No recognized review choice received.")
                reply = hy.read(f"(review {REVIEWS[labels[0]][0]})")
            else:  # parse_request accepted (save-review! <reply-id>)
                ident = int(form[1])
                receipt = review_receipt(db, ident)
                target = directory / f"review-{ident}.sexp"
                entry = {"access": "write", "path": {"type": "path", "path": str(target)}}
                result = yield "item/permissions/requestApproval", {
                    "cwd": str(root), "startedAtMs": time.time_ns() // 1_000_000,
                    "reason": f"Save operator review {ident} as {target.name}.",
                    "permissions": {"fileSystem": {"entries": [entry]}},
                }
                if granted_file(result, target):
                    sandbox_worker(root, "import sys\nwith open(sys.argv[1], 'x') as f: f.write(sys.stdin.read())",
                                   [target], writable=target, input_text=receipt + "\n")
                    reply = hy.read(f"(saved (review-receipt {ident}))")
                else:
                    reply = hy.read(f"(denied (save-review! {ident}))")
        except (GeneratorExit, InterruptedError):
            post_reply(db, turn_id, parent, hy.read("(cancelled)"))
            raise
        except (ValueError, OSError, RuntimeError, subprocess.SubprocessError):
            post_reply(db, turn_id, parent, hy.read("(failed)"))
            raise
        return post_reply(db, turn_id, parent, reply)
