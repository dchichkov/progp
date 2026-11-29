# Inspect model activity

Set the call policy’s `experiment` field to a label when comparing runs. The call inspector includes it in the recorded policy.

The project harness writes `activity.sqlite3` in its output directory. The serial, parallel and researcher commands print the path to their own run journal. Fixtures use the same format and carry the `fixture` backend label.

```sh
hy audit.hy .articoder-runs/first-review/activity.sqlite3
hy audit.hy .articoder-runs/first-review/activity.sqlite3 --id CALL_ID
hy audit.hy .articoder-runs/first-review/activity.sqlite3 --timing
```

The first command lists attempts in order. The second shows the exact harness input, backend, actor, stage, model settings, UTC times, elapsed time, reply or error, reported token usage and public protocol events. Each attempt is committed to SQLite before inference starts. A retry gets a new ID. A hard stop can leave a call marked `started` with its final outcome unknown.

Use `--timing` to compare elapsed seconds for model calls and project CI checks. The JSON lists each attempt separately, even when a stage repeats. An unfinished attempt or a check from before CI timing has a `null` duration.

The recording rules and inspector live in [audit.hy](../audit.hy). A project agent can inspect that file, propose an edit, and run the [audit tests](../test_activity.hy) through CI. In Hy, `inspect-call` opens an existing journal read-only and returns the call and its ordered events. The earlier `python activity.py` command also works.

During planning, the model can spend its optional inspection turn on `(inspect-activity)`. Its next prompt receives up to eight of the current run's most recent project-coder calls in chronological order. Each row contains the call ID, stage, status and decision.

```hy
(import audit [inspect-call])
(get (inspect-call ".articoder-runs/first-review/activity.sqlite3" call-id) "events")
```

The summary shows input and output token counts and the cached portion of input. A dash means the provider omitted the count. The detailed record preserves the usage breakdown it supplied, including reasoning-token counts when available. Counts can include provider context beyond the visible Articoder prompt. Message text and aggregate counts are the finest level of detail this journal captures.

A mail turn’s receipt links its winning call through `activity_id`. Rejected replies keep their text and validation error. Concurrent proposals that lose the commit race are marked `superseded`. For a project milestone, `parsed` means the reader accepted the Lisp syntax. The run report records the subsequent CI and publication decisions.

The journal is local operator data and includes private notices and source code sent as evidence. New journal files are readable and writable by their owner. The adapters record Articoder’s instructions, public assistant output and provider event metadata. Credentials, HTTP authorization headers and hidden reasoning are outside the capture. Codex event timestamps reflect when the adapter reads the CLI output. Earlier runs retain the transcripts and receipts they originally saved.
