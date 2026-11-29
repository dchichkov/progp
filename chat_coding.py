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
from agent_forms import source_of
from git_publish import git
from plan_submission import plan_action, read_plan
from project_forms import literal, parts, read_response
from repo_files import project_root
from repo_views import pin_work, revision_id

ROOT = Path(project_root)
DRIVER = ROOT / "project_agent.hy"
ACTION = re.compile(plan_action.pattern + r"|^\s*\(\s*(?:code|code-status)(?=[\s)])")
STATUS_ACTION = re.compile(r"^\s*\(\s*code-status(?=[\s)])")


def coding_action(source, thread_id, parent, backend, writable=True, event=None):
    if plan_action.match(source):
        if not writable:
            raise ValueError("This chat has explicit read-only access.")
        plan = source_of(read_plan(source))
        return start_coding(thread_id, str(parent), "Execute the submitted Articoder plan.",
                            backend, event=event, plan=plan)
    form = read_response(source)
    if form == hy.read("(code-status)"):
        return coding_status(thread_id)
    if not writable:
        raise ValueError("This chat has explicit read-only access.")
    if isinstance(form, hy.models.Expression) and len(form) == 3:
        goal, ref = parts(form, hy.models.Symbol("code"), 2)
        return start_coding(thread_id, str(parent), literal(goal), backend, literal(ref), event=event)
    goal, = parts(form, hy.models.Symbol("code"), 1)
    return start_coding(thread_id, str(parent), literal(goal), backend, event=event)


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


def thread_jobs(directory, thread_id, *, with_events=False):
    """Yield jobs and, when requested, their originating Desktop turn."""
    legacy = None
    for request in jobs_directory(thread_id).glob("*/request.json"):
        job = request.parent
        event = json.loads(request.read_text()).get("event") if with_events else None
        if with_events and event is None:
            if legacy is None:
                legacy = {}
                mailbox = directory / (thread_id + ".sqlite3")
                if mailbox.is_file():
                    with closing(sqlite3.connect(mailbox.resolve().as_uri() + "?mode=ro", uri=True)) as db:
                        legacy = {job_directory(thread_id, parent): key for parent, key in
                                  db.execute("SELECT id,event FROM messages")}
            event = legacy.get(job)
        yield event, job


def turn_job(directory, thread_id, event):
    return next((job for key, job in thread_jobs(directory, thread_id, with_events=True) if key == event), None)


def coding_thread_status(directory, thread_id, turns=()):
    by_id = {turn["id"]: turn for turn in turns}
    active = False
    for event, job in thread_jobs(directory, thread_id, with_events=bool(by_id)):
        report = run_report(job)
        if event in by_id:
            refresh_coding_turn(by_id[event], job, report)
        if report["status"] == "running":
            active = True
    return {"type": "active", "activeFlags": []} if active else {"type": "idle"}


def run_report(job):
    """Read the durable run status. Recover a lost worker once, under its launch lock."""
    import fcntl
    path = job / "run" / "report.json"

    def read():
        try:
            return json.loads(path.read_text())
        except FileNotFoundError:
            return {"status": "running"}  # Launching, or a worker from before running reports.

    try:
        report = read()
        if report["status"] != "running":
            return report
    except json.JSONDecodeError:
        pass  # Older workers published the final report in place.
    with (job / "worker.lock").open("rb") as lock:
        try:
            fcntl.flock(lock, fcntl.LOCK_EX | fcntl.LOCK_NB)
        except BlockingIOError:
            return {"status": "running"}
        try:
            report = read()
        except json.JSONDecodeError:
            # Preserve the partial output of a pre-atomic worker for inspection.
            path.replace(path.with_suffix(".incomplete"))
            report = {"status": "running"}
        if report["status"] == "running":
            report.update(status="failed", error=f"Worker exited before completing its report. Log: {job / 'worker.log'}")
            path.parent.mkdir(exist_ok=True)
            pending = path.with_suffix(".tmp")
            pending.write_text(json.dumps(report) + "\n")
            pending.replace(path)
        return report


_COLORS = "amber ash blue bronze coral cream gold gray green indigo jade lilac lime olive pearl plum red rose ruby sage sand teal violet white".split()
_ANIMALS = "auk badger bear bison crane dove fawn finch fox gecko hare heron ibis jay koala lynx mink moth newt otter owl puma seal wren".split()


def coder_name(actor):
    match = re.fullmatch(r"coder-([0-9a-f]{32})@progp\.test", actor)
    if not match:
        return actor
    number = int(match[1], 16)
    base = f"coder-{_COLORS[number % len(_COLORS)]}-{_ANIMALS[number // len(_COLORS) % len(_ANIMALS)]}"
    registry = ROOT / ".articoder-runs" / "chats" / "coder-names.sqlite3"
    registry.parent.mkdir(mode=0o700, parents=True, exist_ok=True)
    with closing(sqlite3.connect(registry, timeout=15)) as db, db:
        db.execute("CREATE TABLE IF NOT EXISTS names(actor TEXT PRIMARY KEY, name TEXT UNIQUE NOT NULL)")
        row = db.execute("SELECT name FROM names WHERE actor=?", (actor,)).fetchone()
        if row:
            return row[0]
        db.execute("BEGIN IMMEDIATE")
        row = db.execute("SELECT name FROM names WHERE actor=?", (actor,)).fetchone()
        if row:
            return row[0]
        name = base
        suffix = 1
        while db.execute("SELECT 1 FROM names WHERE name=?", (name,)).fetchone():
            suffix += 1
            name = f"{base}-{suffix}"
        db.execute("INSERT INTO names VALUES (?,?)", (actor, name))
        return name


def job_summary(job):
    request = json.loads((job / "request.json").read_text())
    report = run_report(job)
    lines = [f"Project coder {report['status']}. Goal: {request['goal'][:500]}"]
    if actor := report.get("identity") or request.get("identity"):
        lines.append("Coder: " + coder_name(actor))
    for key in ("branch", "commit", "error"):
        if report.get(key):
            lines.append(f"{key}: {str(report[key])[:400]}")
    return "\n".join(lines)


def latest_summary(thread_id):
    job = latest_job(thread_id)
    return job_summary(job) if job else "This chat has no project coding runs."


def coder_address(thread_id):
    job = latest_job(thread_id)
    if job is None:
        raise ValueError("This chat has no project coding runs.")
    request = json.loads((job / "request.json").read_text())
    actor = request.get("identity") or run_report(job).get("identity")
    if not actor:
        raise ValueError("This run has no recorded coder identity.")
    return coder_name(actor), actor


def progress(job, report):
    """Render the run's recorded stages and final result."""
    request = json.loads((job / "request.json").read_text())
    report_file = job / "run" / "report.json"
    lines = [f"Project coder started on {request['base'][:12]}. Goal: {request['goal']}"]
    if actor := report.get("identity") or request.get("identity"):
        lines.append("Coder: " + coder_name(actor))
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
    if report["status"] == "running":
        return "\n\n".join(lines)
    if report["status"] == "passed":
        lines.append(f"Project coder passed CI. Local review branch: {report['branch']}\n"
                     f"Commit: {report['commit']}\nPatch: {job / 'run' / 'change.patch'}")
    else:
        lines.append("Project coder failed: " + report.get("error", "See report."))
        for i, attempt in enumerate(report.get("attempts", []), 1):
            if attempt.get("rejected"):
                lines.append(f"Edit {i}: {attempt['rejected']}")
    lines.append(f"Report: {report_file}")
    return "\n\n".join(lines)


def refresh_coding_turn(turn, job, report=None):
    if report is None:
        report = run_report(job)
    finished = report["status"] != "running"
    turn["items"][-1]["text"] = progress(job, report)
    turn["status"] = "completed" if finished else "inProgress"
    end = int((job / "run" / "report.json").stat().st_mtime) if finished else None
    turn["completedAt"] = end
    turn["durationMs"] = max(0, end - turn["startedAt"]) * 1000 if end is not None else None
    return finished


def describe(job):
    report = run_report(job)
    text = progress(job, report)
    if report["status"] == "running":
        text += "\n\nRunning. Inspect its edits with (eval (changes coder-draft))."
    return text


def coding_status(thread_id):
    if not sys.platform.startswith("darwin"):
        return "Project coding requires the macOS project CI runner."
    job = latest_job(thread_id)
    return describe(job) if job else "This chat has no project coding runs."


def delegation_base(thread_id, branch, ref):
    if ref is not None:
        return revision_id(ROOT, ref)
    from chat_draft import directory, locked_checkout
    if not (directory(thread_id) / "checkout").is_dir():
        return pin_work(ROOT, branch)
    with locked_checkout(thread_id) as (checkout, _):
        base = pin_work(checkout, branch)
        git(ROOT, "fetch", "--no-tags", "--no-write-fetch-head", str(checkout),
            f"{base}:refs/heads/{branch}-base")
        return base


def start_coding(thread_id, turn_id, goal, backend, ref=None, *, event=None, plan=None):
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
            base = delegation_base(thread_id, branch, ref)
            actor = "coder-" + hashlib.sha256(thread_id.encode()).hexdigest()[:32] + "@progp.test"
            args = [sys.executable, "-m", "hy", str(DRIVER), "--identity", actor,
                    "--root", str(ROOT), "--ref", base,
                    "--plan=" + plan if plan is not None else "--goal=" + goal,
                    "--out", str(job / "run"), "--branch", branch, "--keep-checkout",
                    "--fixture" if backend == "fixture" else "--subscription"]
            pending = job / "request.tmp"
            request = dict(goal=goal, base=base, branch=branch, event=event, identity=actor)
            if plan is not None:
                request["plan"] = plan
            pending.write_text(json.dumps(request))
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
