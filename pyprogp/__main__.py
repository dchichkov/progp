"""The same checked Python turns on stdin that a model can send to Session.turn."""

import argparse
import code

from . import open_session
from .syntax import _max_source


class Console(code.InteractiveConsole):
    def __init__(self, session):
        super().__init__()
        self.session = session

    def runsource(self, source, filename="<console>", symbol="single"):
        if source.strip() in {"quit()", "exit()"}:
            raise SystemExit
        try:
            if len(source) > _max_source:
                raise ValueError("Python input exceeds the checked source limit")
            if self.compile(source, filename, symbol) is None:
                return True
            if any(line.strip() and not line.lstrip().startswith("#") for line in source.splitlines()):
                print(self.session.turn(source))
        except Exception as exc:
            self.write(f"{type(exc).__name__}: {exc}\n")
        return False


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("--store", default=":memory:", help="SQLite revision store (default in memory)")
    args = parser.parse_args()
    with open_session(args.store) as session:
        Console(session).interact(
            "Articoder Python REPL. Enter a def, an assignment, or an expression.\n"
            "Use source(f), edit(f, old, new), or help() to see the available operations."
        )


if __name__ == "__main__":
    main()
