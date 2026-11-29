# Articoder homepage

Run `hy homepage.hy` with the project's Hy environment and open <http://127.0.0.1:8080/>. Use `--port` to select a different port. Run `hy test_homepage.hy` for the page and demo tests.

The three GET views run the writer experiment from `abstract/self_edit.hy` and `abstract/prog.hy`. Each request starts from the same quoted forms and permits one edit at each level. Only fixed example IDs enter the handler. The page renders on the server and works with JavaScript disabled.

To deploy a standalone copy, install the project's Hy version and copy `homepage.hy`, `homepage_view.hy`, `abstract/self_edit.hy`, and `abstract/prog.hy` with the same relative paths. Run it as an unprivileged service bound to loopback and proxy HTTPS to that port from your web server. The demo needs no Git checkout, credentials, mailbox, or live agent process. The SSH remote mentioned on the homepage is a separately configured Articoder host.
