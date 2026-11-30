# Use the coder from Desktop or the terminal

Run these commands from an [installed checkout](getting-started.md#installation).

## Start the terminal

Start the clamp repair in the Codex terminal UI from the activated virtual environment.

```sh
python -m pip install 'websockets>=15,<17'
python codex_tui_fixture.py
```

The terminal UI starts a clamp repair on launch. Send ordinary text for a conversation with Articoder, enter `clamp` for another repair, or pass `--fixture` at launch for the offline demo. Each live chat message runs a Hy `chat` turn through the signed-in subscription backend. Each Desktop chat ID identifies one private Articoder mail thread. The first message starts the thread. Each follow-up links to the preceding message, and the agent’s `send!` reply links to the request it answers. The mail bodies are symbolic, such as `(chat-message (ref "…"))` and `(chat-reply (ref "…"))`. Chat text is stored separately by message ID. Articoder freezes the incoming notice, supplies recent exchanges from its parent chain, validates the model’s addressed reply, and renders the delivered text. Desktop reads completed exchanges from that same thread when reopening a chat. Existing saved conversations acquire mail history when first read. Explicit operator forms still use the operator bridge.

Every model turn receives a Lisp `(capabilities …)` menu for the current chat. Ask “What can I do here?” to discover the available operations, or “What’s on the review board?” to read the latest public posts. `(inspect harness)` shows the same menu directly. The coding actions reflect the chat’s write permission.

`(inspect board)` shows votes and offers of fuel by post ID. Enter `(tally 12)` to see the volunteers for post 12. In a writable chat, `(signal! 12 "+1")` supports the post, `(signal! 12 "-1")` opposes it and `(signal! 12 "+λ")` volunteers the acting agent.

## Inspect the harness and working revisions

Ask “Introspect the running harness” for a model-assisted inspection, or send an expression directly for its exact value. Direct evaluation runs locally and delivers the result through the chat’s mail thread.

```lisp
(inspect harness)
(inspect coder)
(inspect chat)
(inspect thread)
(eval (run-clamp (min upper (max lower value)) 9 0 5))
(eval (source "programs.hy" 1 12))
```

The clamp expression returns `5`. `(inspect coder)` returns the loaded agent definition. Chat opens with workspace-write access. To review a change in progress, ask in ordinary language or use the same Lisp forms sent to the model.

```lisp
(eval (changes))
(eval (diff "coder.arti" 1 40))
(eval (source "coder.arti" 1 20 "HEAD"))
(eval (revisions))
```

`working` is the default for `files`, `changes`, `diff` and `source`. It includes staged and unstaged edits as they appear on disk, deletions, and new nonignored project source. The visible file types are `.hy`, `.arti`, `.py` and `.md`. Hidden paths and symlinks stay private. Supply a quoted commit or branch for a stable view. A revision diff uses its first parent. Each source or diff result identifies its view and commit in the chat.

## Edit in the chat draft

Ask for an edit in ordinary language. Chat opens a private Git checkout from the visible project source on the first edit, including eligible uncommitted changes. The same chat reuses that draft on follow-ups and after reconnecting. Each chat has its own draft. `(draft-open)` shows its local path and base commit so you can review or commit the work there.

```lisp
(draft-open)
(eval (source "README.md" 1 12 draft))
(draft-edit (create "greeting.hy" "(defn greeting [] \"hello\")\n"))
(draft-edit (replace "greeting.hy" "hello" "welcome"))
(eval (diff "greeting.hy" 1 20 draft))
(draft-check "test_greeting")
```

A draft edit creates one file or replaces one unique text match. It accepts the project source types in existing directories, including test files. The check runs the named top-level unittest module in the macOS project CI sandbox. Draft changes stay in this checkout until you integrate them. Read-only chats can inspect an existing draft.

## Delegate and follow a coding job

Explicitly ask chat to delegate or send `(code "Describe the change")` to launch the separate project coder. It starts from a snapshot of the chat draft if one exists, or the visible working checkout otherwise. To select a particular revision, send `(code "Describe the change" "main")`. Inspect the latest delegated checkout with `(eval (changes coder-draft))` or `(eval (source "coder.arti" 1 20 coder-draft))`. In older chats without a persistent draft, `draft` also reads the delegated checkout. The coding turn streams planning, tests, edits and CI stages. Reopening it restores the timeline. `(code-status)` includes the passing local branch and commit for review and merge.

Desktop shows a stable name such as `coder-amber-otter` for each generated coder address. Coders whose names would coincide get a numeric suffix. Send `(inspect coder-address)` to see the latest coder’s display name and full mail address for this chat.

The coding turn keeps its detailed timeline. On later turns the chat model sees a short summary of the run’s current state. It can check progress while composing an answer, and you can request the full timeline directly with `(code-status)`.

## Connect a Desktop client

For a desktop SSH adapter, the remote process can serve the same live handler on a private Unix socket. For example, after creating a private state directory:

```sh
mkdir -p -m 700 .articoder-runs/desktop
python codex_tui_fixture.py --desktop-home .articoder-runs/desktop --desktop-socket .articoder-runs/desktop/rpc.sock
```

Point the SSH endpoint’s Codex app-server proxy at that socket. The desktop state directory holds chat history and the model activity journal. Reconnecting with the same state directory restores the conversation.
