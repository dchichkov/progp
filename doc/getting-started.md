# Install Articoder and run the coder

## Installation

Articoder runs from a Git checkout and requires Git and Python 3.10–3.15. Clone the repository and create a virtual environment. If your Python command is `python3`, use it in place of `python`.

```sh
git clone https://github.com/dchichkov/progp.git
cd progp
python -m venv .venv
```

Activate `.venv` in your shell. [Activation commands by shell](https://docs.python.org/3/library/venv.html#how-venvs-work)

Install Hy and verify the setup with the offline coding harness.

```sh
python -m pip install hy==1.3.1
hy coder.hy --fixture
```

The fixture starts with a failing clamp function, applies a fixed repair, and prints `PASS (6/6)`. The serial clamp harness and the project bootstrap both use your ChatGPT subscription by default for live proposals.

## Repair a clamp function

The task is to clamp an integer to an inclusive interval. The starting revision, `(max lower value)`, returns 9 for an upper bound of 5. In `programs.hy`, the goal holds a quoted starting form and six input/output examples. The harness tests the form, asks Sol for a revision, reads the returned S-expression as data, and walks it with bindings for the three parameters and two operators. Each run prints revision hashes, diagnoses and test results. The revision history lives in memory for the duration of the run. Python handles the command-line options and the API request.

For a live clamp repair using your ChatGPT plan, sign in to a recent Codex CLI with `codex login`, then run `hy coder.hy`. Articoder sends the goal and failing examples to an ephemeral `codex exec` session. It validates the returned Lisp form and runs the six tests locally. The subscription backend supplies a short Articoder instruction and disables apps, plugins, and bundled skills for that request. The model returns one bare S-expression as text. Codex wraps the reply and usage counters in local JSON events. Input usage includes the surrounding Codex session context.

To run the clamp example with an API key, set `OPENAI_API_KEY` in your environment and run the harness from the repository directory.

```sh
hy coder.hy --api-key
```

The harness calls Sol through the OpenAI Responses API. To read the key from a file instead, run `hy coder.hy --key-file /path/to/key`.

The API-key clamp harness allows at most three model requests, each with a 4,096-byte prompt limit and 1,024 output tokens. The program prints usage and estimated cost for each response. At the documented standard rates of $2 per million input tokens and $10 per million output tokens, even three full requests would cost about $0.06 or less. Each invocation starts a fresh run. A harness that explicitly requests file evidence can use up to 96 KiB of input on that request. [GPT-6.2 Sol pricing](https://developers.openai.com/api/docs/models/gpt-6.2-sol)

A live Sol run repaired the two upper-bound failures with `(min upper (max lower value))` on its first proposal. All six cases passed. The API reported 105 input tokens and 11 output tokens, for an estimated $0.00032.
