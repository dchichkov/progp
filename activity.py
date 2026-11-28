"""Compatibility entry point for the model activity journal in audit.hy."""
try:
    import hy  # Register the Hy import hook for Python callers.
except ModuleNotFoundError as error:
    if __name__ != "__main__" or error.name != "hy":
        raise
    import os
    import sys
    from pathlib import Path

    os.execvp("hy", ["hy", str(Path(__file__).with_name("audit.hy")), *sys.argv[1:]])

from audit import (
    Journal, POLICY_FIELDS, REPLY_FIELDS, demo_journal, disposition, inspect_call,
    main, model_call, now, record_api_item, record_api_request, record_codex_event,
    transport_event,
)

if __name__ == "__main__":
    main()
