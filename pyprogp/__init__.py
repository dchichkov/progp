"""A Python interface to Articoder's checked programs and revision store."""

from contextlib import closing, contextmanager

import hy  # Install the import hook for the existing harness.
from agent_forms import checked_source, compile_agent as _compile_agent
from prog_checkpoint import freeze, thaw
from prog_eval import FuelExhausted, Need, compile_prog, start
from prog_library import data, library
from prog_store import Space
from releases import open_store

from .session import open_session
from .syntax import capability_names, definition, expression, python_source

__all__ = [
    "FuelExhausted", "Need", "compile_agent", "compile_program", "data", "definition",
    "expression", "freeze", "library", "open_session", "open_space", "python_source", "start", "thaw",
]


def compile_program(source, caps=None, *, fuel=4096):
    """Compile Python source with only the supplied Articoder capability names."""
    return compile_prog(definition(source), {} if caps is None else capability_names(caps), fuel)


def compile_agent(source, *, address=None):
    """Check an @agent definition with the legacy agent reader and role checker."""
    form = definition(source)
    checked_source(form)
    return _compile_agent(form, address)


@contextmanager
def open_space(path=":memory:", caps=None):
    """Open the harness SQLite store. Its callable revisions outlive the connection."""
    with closing(open_store(str(path))) as db:
        yield Space(db, {} if caps is None else capability_names(caps))
