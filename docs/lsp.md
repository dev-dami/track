# LSP Server

Track's language server is part of the self-hosted compiler:

```bash
trackc lsp
```

It speaks JSON-RPC 2.0 over stdin/stdout with `Content-Length` framing
(the LSP base protocol) and is written in Track (`compiler/src/lsp.trk`).
It replaced the Rust `track-lsp` binary, which has been deleted with the
rest of the Rust code.

## Features

| Method | Behaviour |
|--------|-----------|
| `initialize` | Full text sync, completion (trigger `.` `:`), hover |
| `initialized` | Logs "Track LSP server initialized" (`window/logMessage`) |
| `textDocument/didOpen`, `didChange`, `didSave` (with text) | Publishes diagnostics |
| `textDocument/completion` | Keywords, types, built-ins, macros, and the file's own functions and enum/union variants |
| `textDocument/hover` | Docs for keywords, types, `print`/`read`, and macros |
| `shutdown`, `exit` | Exit status 0 after `shutdown`, 1 without it |

Any other request gets `-32601 Method not found`; requests before
`initialize` get `-32002`, requests after `shutdown` get `-32600`, and a
body that is not JSON gets `-32700`. Unknown notifications are ignored.

## Diagnostics

Diagnostics are exactly what `trackc check` reports: lexer, parser,
ownership and lifecycle errors, plus warnings (severity 2), each with its
line, column and code (`E0200`, `W0301`, ...). The buffer is checked under
its real path, so `import`s resolve as they do for `trackc check`; an
error inside an imported file is reported on line 1 with that file's
`path:line:col` in the message.

trackc stops at the first error by exiting, so the server never runs the
checker in-process: every analysis writes the buffer and its path to a
private scratch directory, `$TMPDIR/trackc-lsp-<tag>`, forks a checker
process that writes into that directory, and reads its output. Linux
only. A checker crash becomes a diagnostic, never a dead server.

- **Warm zygote.** For a `.trk` document the checker is forked from a
  zygote: a child of the server that has lexed and parsed the imports of
  the buffer (transitively) and then waits. Each check forks it and only
  parses the buffer before checking the whole program. Before using what
  was loaded, the checker compares the buffer's import list, how every
  import resolves, and the inode, size, mtime and ctime of every imported
  file; on any difference the zygote is replaced. The server keeps one
  zygote, for the last document checked. It exits when the server does.
- **Reusing the imports' check.** A helper forked from the zygote runs
  symbols, the checker and lifecycle inference over the imports once, then
  checks only the buffer's items on top of that. It does so when the buffer
  adds only functions and constants, all after its last file import, under
  names the imports neither declare nor call (nor, for a function, within a
  "did you mean" distance of a call they leave unresolved). Anything else,
  and imports whose check fails or warns in the type checker (lifecycle
  warnings are kept and replayed), takes the full check in the warm zygote.
  Either way the diagnostics are those of `trackc check`.
- **Cold check.** A markdown block, and any buffer the zygote cannot
  serve (an import that is missing, broken or raises warnings, an imported
  file that changes while it loads, a buffer of 16 MiB or more, a buffer
  that does not parse when the zygote starts), is checked by a plain fork
  of the server, which loads everything itself. Both paths print the same
  diagnostics.
- **Time limit.** A check gets `$TRACKC_LSP_TIMEOUT` seconds, default 10,
  once from start to end: the zygote's loading, the warm checker and any
  cold fallback share one deadline. A check that runs out of time publishes
  one diagnostic, `trackc: check timed out after <secs>s`, and the server
  keeps answering.
- **Processes.** The server waits with `ppoll` for the zygote's reply or
  for a cold checker to exit. If the deadline expires, the server kills
  and reaps its own child. Each forked helper closes the editor's input
  and output and asks Linux to send it `SIGKILL` if its parent dies.
  Killing the server also stops an idle or loading zygote, a warm check
  running under it, and any cold check.
- **Redirect failures.** A checker that cannot open its output files (the
  scratch directory was removed) does not run; the server publishes
  `trackc: cannot write to the scratch directory`.
- **Scratch directory.** `<tag>` is a fresh UUID from
  `/proc/sys/kernel/random/uuid`, and the directory is made with
  `mkdir -m 700`, which refuses any existing path (a planted symlink
  included). If that fails, the server keeps running but publishes no
  diagnostics and sends one `window/logMessage` saying so. The directory
  is removed on exit, and a reaper process removes it within about a
  second when the server dies any other way (SIGTERM, SIGKILL).
- **NUL bytes.** Messages are handled as NUL-terminated text: an escaped
  `\u0000` in a document is dropped, and a raw NUL byte (invalid JSON)
  cuts its message short, which gets a parse error reply.

## Supported Files

| File Type | Diagnostics | Completion |
|-----------|-------------|------------|
| `.trk` | Yes | Yes |
| `.md` / `.markdown` (```` ```track ```` / ```` ```trk ```` blocks) | Yes, per block | Keywords and built-ins |

## Editors

Neovim: `editor/nvim` launches `{ "trackc", "lsp" }` through
`nvim-lspconfig`; see `editor/nvim/README.md`.

Any LSP client: run the command `trackc` with the argument `lsp`, for
`*.trk` (and optionally `*.md`) files.

## Tests

```bash
tests/lsp/run.sh path/to/trackc
```

replays the recorded sessions in `tests/lsp/cases/`. It also checks signal
handling while an import is blocked on a FIFO (`tests/lsp/signals.sh`).
`--update` re-records them.

## Syntax Highlighting

A TextMate grammar is provided in `grammars/track.tmLanguage.json`.

### GitHub

To add Track syntax highlighting to GitHub, submit a PR to [github-linguist/linguist](https://github.com/github-linguist/linguist).

### VS Code

```bash
mkdir -p ~/.vscode/extensions/track-syntax/syntaxes
cp grammars/track.tmLanguage.json ~/.vscode/extensions/track-syntax/syntaxes/
```
