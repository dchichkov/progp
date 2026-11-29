"""Persistent source edits and focused, sandboxed checks for one chat."""
from contextlib import closing, contextmanager
import hashlib
import os
from pathlib import Path
import re
import sqlite3
import sys
from tempfile import NamedTemporaryFile, TemporaryDirectory

import hy
from hy.models import Expression, String, Symbol

import chat_coding
from agent_forms import source_of
from git_publish import git
from project_ci import check_project
from project_forms import edit_path, edits, literal, parts, read_response
from repo_views import pin_work, work_blob

ACTION = re.compile(r"^\s*\(\s*draft-(?:open|edit|check)(?=[\s)])")


def directory(thread_id):
    return chat_coding.jobs_directory(thread_id) / "draft"


def _initialize(state, thread_id):
    checkout = state / "checkout"
    if not checkout.exists():
        branch = "articoder/draft-" + hashlib.sha256(thread_id.encode()).hexdigest()[:24]
        base = pin_work(chat_coding.ROOT, branch)
        with TemporaryDirectory(dir=state) as tmp:
            new = Path(tmp) / "checkout"
            new.mkdir()
            git(new, "init", "--quiet")
            git(new, "fetch", "--quiet", "--no-tags", str(chat_coding.ROOT), base)
            git(new, "checkout", "--quiet", "--detach", base)
            new.rename(checkout)
    return checkout


def _finish_edit(db, checkout):
    # The intent and turn receipt share a SQLite row. Recover the gap between the
    # filesystem rename and recording success before exposing the checkout again.
    for key, name, before, content in db.execute(
            "SELECT receipt,path,prior,content FROM edits WHERE content IS NOT NULL"):
        path = checkout / name
        if path.resolve() != path:
            raise ValueError("Draft path contains a symlink.")
        current = work_blob(checkout, name)[0] if path.exists() else None
        data = content.encode()
        if current != data:
            digest = hashlib.sha256(current).hexdigest() if current is not None else None
            if digest != before:
                raise ValueError(f"Draft file changed outside chat during edit: {name}")
            with NamedTemporaryFile(dir=path.parent, delete=False) as pending:
                tmp = Path(pending.name)
                try:
                    pending.write(data)
                    pending.flush()
                    if current is not None:
                        os.fchmod(pending.fileno(), path.stat().st_mode & 0o777)
                    tmp.replace(path)
                finally:
                    tmp.unlink(missing_ok=True)
        with db:
            db.execute("UPDATE edits SET content=NULL WHERE receipt=?", (key,))


@contextmanager
def locked_checkout(thread_id, *, create=False):
    import fcntl
    state = directory(thread_id)
    if create:
        state.mkdir(mode=0o700, parents=True, exist_ok=True)
    elif not (state / "checkout").is_dir():
        raise ValueError("This chat has no open draft. Use (draft-open) to start one.")
    with (state / "draft.lock").open("a+b") as lock:
        fcntl.flock(lock, fcntl.LOCK_EX)
        checkout = _initialize(state, thread_id) if create else state / "checkout"
        with closing(sqlite3.connect(state / "edits.sqlite3")) as db:
            db.execute("CREATE TABLE IF NOT EXISTS edits(receipt TEXT PRIMARY KEY, path TEXT NOT NULL,"
                       " action TEXT NOT NULL, prior TEXT, content TEXT)")
            _finish_edit(db, checkout)
            yield checkout, db


def _edit(checkout, db, receipt, change):
    signature = hashlib.sha256(source_of(change).encode()).hexdigest()
    prior = db.execute("SELECT path,action FROM edits WHERE receipt=?", (receipt,)).fetchone()
    if prior:
        if prior[1] != signature:
            raise ValueError(f"This step already edited {prior[0]}. Inspect the draft before continuing.")
        return prior[0]
    if not isinstance(change, Expression) or not change or change[0] not in (Symbol("create"), Symbol("replace")):
        raise ValueError("Use (draft-edit (create path text)) or (draft-edit (replace path old new)).")
    args = parts(change, change[0], 2 if change[0] == Symbol("create") else 3)
    name = literal(args[0])
    if not all(isinstance(arg, String) for arg in args):
        raise ValueError("Draft edits require literal strings.")
    # The project edit validator guards paths and unique matches. Drafts also allow test files.
    if change[0] == Symbol("replace"):
        edit_path(checkout, name, None, allow_tests=True)
        old = work_blob(checkout, name)[0]
    else:
        old = None
    form = Expression([Symbol("edits"), change])
    pending = edits(form, checkout, {name: old.decode()} if old is not None else {}, None, allow_tests=True)
    content = pending[name]
    if len(content.encode()) > 131072:
        raise ValueError("Draft files must fit the 128 KiB source limit.")
    with db:
        db.execute("INSERT INTO edits(receipt,path,action,prior,content) VALUES (?,?,?,?,?)",
                   (receipt, name, signature, hashlib.sha256(old).hexdigest() if old is not None else None, content))
    _finish_edit(db, checkout)
    return name


def draft_action(source, thread_id, receipt, writable):
    if not writable:
        raise ValueError("This chat has explicit read-only access.")
    if os.name != "posix":
        raise ValueError("Chat draft locking requires a POSIX host.")
    form = read_response(source)
    op = form[0]
    if op == Symbol("draft-open"):
        parts(form, op, 0)
    elif op == Symbol("draft-edit"):
        change, = parts(form, op, 1)
    elif op == Symbol("draft-check"):
        module = literal(parts(form, op, 1)[0])
        if not re.fullmatch(r"test_[a-zA-Z0-9_]+", module):
            raise ValueError("Choose a top-level unittest module, e.g. test_homepage.")
        if sys.platform != "darwin":
            raise ValueError("Draft checks require the macOS project CI runner.")
    else:
        raise ValueError("Unknown draft action.")
    with locked_checkout(thread_id, create=True) as (checkout, db):
        if op == Symbol("draft-edit"):
            result = [Symbol("edited"), _edit(checkout, db, receipt, change)]
        elif op == Symbol("draft-check"):
            if not any((checkout / (module + ext)).is_file() and not (checkout / (module + ext)).is_symlink()
                       for ext in (".py", ".hy")):
                raise ValueError(f"No such test module in the draft: {module}")
            checked = check_project(checkout, [module])
            result = [Symbol("checked"), module, Symbol("passed" if checked["passed"] else "failed"),
                      checked["tests"], checked["log"][-3000:]]
        else:
            result = [Symbol("draft"), str(checkout), git(checkout, "rev-parse", "HEAD")]
        return source_of(Expression([hy.as_model(item) for item in result]))
