# Live development backlog

- [ ] **Keep time to a verified repair under control.** Re-run a representative self-repair after harness changes, using the same model, power mode and CI worker count. Use `hy audit.hy RUN/activity.sqlite3 --timing` to find avoidable waits in CI, process startup and orchestration. Aim for model calls to account for most of the wait. Once they do, put stable Lisp forms and shared source before changing task details, check provider-reported cached and uncached input tokens, and favor short Lisp replies that express the exact edit. Count retries and compare end-to-end time with the same acceptance and regression tests.

- [ ] [Address the first architectural review](FEEDBACK.md#first-architectural-review).
- [ ] [Address the second architectural review](FEEDBACK.md#second-architectural-review).
- [ ] [Track the remaining work on process budgets](FEEDBACK.md#process-budgets).
- [ ] [Address the third, forth and other architectural reviews](FEEDBACK.md#very-large-file-navigate-it-carefully).
- [ ] See how Articoder as a harness is doing on Aider Polyglot/Python Subset benchmark, with Sol model.
- [ ] Suspend and safely interruptable logic should be there, in the spirit of Orseau and Armstrong's Safely Interruptible Agents
- [ ] **English should describe Articoder, rather than constitute a significant portion of Articoder's executable logic.**