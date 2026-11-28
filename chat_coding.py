"""Launch the existing project coder and locate its report from the originating chat."""
from contextlib import closing
import hashlib
import json
import re
import threading
from pathlib import Path
import sqlite3
import subprocess
import sys

import hy
from project_forms import literal, parts, read_response
from repo_files import project_root
from repo_views import pin_work, revision_id

ROOT = Path(project_root)
DRIVER = ROOT / "project_agent.hy"
ACTION = re.compile(r"^\s*\(\s*(?:code|code-status)(?=[\s)])")


def coding_action(source, thread_id, parent, backend, writable=True):
    form = read_response(source)
    if form == hy.read("(code-status)"):
        return coding_status(thread_id)
    if not writable:
        raise ValueError("This chat has explicit read-only access.")
    if isinstance(form, hy.models.Expression) and len(form) == 3:
        goal, ref = parts(form, hy.models.Symbol("code"), 2)
        return start_coding(thread_id, str(parent), literal(goal), backend, literal(ref))
    goal, = parts(form, hy.models.Symbol("code"), 1)
    return start_coding(thread_id, str(parent), literal(goal), backend)


def jobs_directory(thread_id):
    return ROOT / ".articoder-runs" / "chats" / thread_id.encode().hex()


def latest_job(thread_id):
    requests = jobs_directory(thread_id).glob("*/request.json")
    newest = max(requests, key=lambda p: p.stat().st_mtime_ns, default=None)
    return newest.parent if newest else None


def draft_checkout(thread_id):
    job = latest_job(thread_id)
    if job is None:
        raise ValueError("This chat has no project coding runs.")
    checkout = job / "run" / "checkout"
    if not (checkout / ".git").is_dir():
        raise ValueError("No draft checkout is available yet for this run. See (code-status).")
    return checkout


def job_directory(thread_id, parent):
    key = hashlib.sha256(f"{thread_id}/{parent}".encode()).hexdigest()
    return jobs_directory(thread_id) / key


def turn_job(directory, thread_id, event):
    mailbox = directory / (thread_id + ".sqlite3")
    if not mailbox.is_file():
        return None
    with closing(sqlite3.connect(mailbox.resolve().as_uri() + "?mode=ro", uri=True)) as db:
        row = db.execute("SELECT id FROM messages WHERE event=?", (event,)).fetchone()
    if row:
        job = job_directory(thread_id, row[0])
        if (job / "request.json").is_file():
            return job
    return None


def worker_running(job):
    import fcntl
    with (job / "worker.lock").open("rb") as lock:
        try:
            fcntl.flock(lock, fcntl.LOCK_SH | fcntl.LOCK_NB)
        except BlockingIOError:
            return True
    return False


def progress(job):
    """Render a stable, append-only transcript from this job’s journal and terminal report."""
    request = json.loads((job / "request.json").read_text())
    report_file = job / "run" / "report.json"
    lines = [f"Project coder started on {request['base'][:12]}. Goal: {request['goal']}"]
    finished = not worker_running(job)
    journal = job / "run" / "activity.sqlite3"
    if journal.exists():
        with closing(sqlite3.connect(journal.resolve().as_uri() + "?mode=ro", uri=True)) as db:
            if db.execute("SELECT 1 FROM sqlite_master WHERE name='calls'").fetchone():
                labels = {"plan": "Planning the change", "test": "Writing the acceptance test",
                          "edit": "Preparing an edit", "review": "Reviewing the tested patch",
                          "baseline-ci": "Running baseline tests", "reproduce": "Checking for the expected failure",
                          "acceptance-ci": "Testing the edit", "regression-ci": "Running regression tests"}
                query = "SELECT stage,started_at FROM calls"
                if db.execute("SELECT 1 FROM sqlite_master WHERE name='project_checks'").fetchone():
                    query += " UNION ALL SELECT stage,started_at FROM project_checks"
                for stage, at in db.execute(query + " ORDER BY started_at"):
                    lines.append(f"{at[11:19]} UTC · {labels.get(stage, stage)}")
    if finished:
        if report_file.exists():
            report = json.loads(report_file.read_text())
            if report["status"] == "passed":
                lines.append(f"Project coder passed CI. Local review branch: {report['branch']}\n"
                             f"Commit: {report['commit']}\nPatch: {job / 'run' / 'change.patch'}")
            else:
                lines.append("Project coder failed: " + report.get("error", "See report."))
                for i, attempt in enumerate(report.get("attempts", []), 1):
                    if attempt.get("rejected"):
                        lines.append(f"Edit {i}: {attempt['rejected']}")
            lines.append(f"Report: {report_file}")
        else:
            lines.append(f"Project coder exited before producing a report. Log: {job / 'worker.log'}")
    return "\n\n".join(lines), finished


def refresh_coding_turn(turn, job):
    text, finished = progress(job)
    turn["items"][-1]["text"] = text
    turn["status"] = "completed" if finished else "inProgress"
    end = None
    if finished:
        report = job / "run" / "report.json"
        end = int((report if report.exists() else job / "worker.log").stat().st_mtime)
    turn["completedAt"] = end
    turn["durationMs"] = max(0, end - turn["startedAt"]) * 1000 if end is not None else None
    return finished


def describe(job):
    text, finished = progress(job)
    return text if finished else text + "\n\nRunning. Inspect its edits with (eval (changes draft))."


def coding_status(thread_id):
    if not sys.platform.startswith("darwin"):
        return "Project coding requires the macOS project CI runner."
    job = latest_job(thread_id)
    return describe(job) if job else "This chat has no project coding runs."


def start_coding(thread_id, turn_id, goal, backend, ref=None):
    if sys.platform != "darwin":
        raise ValueError("The project coder needs macOS sandbox-exec for CI.")
    import fcntl
    if not isinstance(goal, str) or not goal.strip() or len(goal.encode()) > 12000 or "\x00" in goal:
        raise ValueError("Supply a nonempty project goal up to 12 KB.")
    job = job_directory(thread_id, turn_id)
    job.mkdir(mode=0o700, parents=True, exist_ok=True)
    request_file = job / "request.json"
    with (job / "worker.lock").open("a+b") as lock:
        try:
            fcntl.flock(lock, fcntl.LOCK_EX | fcntl.LOCK_NB)
        except BlockingIOError:
            return "The project coder is already running for this turn. Use (code-status) for its result."
        if not request_file.exists():
            branch = "articoder/chat-" + job.name[:16]
            base = revision_id(ROOT, ref) if ref is not None else pin_work(ROOT, branch)
            args = [sys.executable, "-m", "hy", str(DRIVER),
                    "--root", str(ROOT), "--ref", base, "--goal=" + goal,
                    "--out", str(job / "run"), "--branch", branch, "--keep-checkout",
                    "--fixture" if backend == "fixture" else "--subscription"]
            pending = job / "request.tmp"
            pending.write_text(json.dumps(dict(goal=goal, base=base, branch=branch)))
            pending.replace(request_file)
            with (job / "worker.log").open("ab") as log:
                # The child inherits this lock so its status survives desktop reconnects.
                try:
                    process = subprocess.Popen(args, cwd=ROOT, stdin=subprocess.DEVNULL, stdout=log,
                                               stderr=log, pass_fds=(lock.fileno(),), start_new_session=True)
                except OSError as error:
                    log.write(str(error).encode())
                else:
                    threading.Thread(target=process.wait, daemon=True).start()
    return describe(job)
