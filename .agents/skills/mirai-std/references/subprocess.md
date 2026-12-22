# std/subprocess

The only way to run child processes in the repository. Why not `core:os`:
[workarounds](../../../../docs/ODIN_WORKAROUNDS.md).

## API

- `start` launches, `exec` runs to the end and captures, and `detached` outlives the caller.
- `read`, `write` and `wait` with 0 never block. A child that fills a pipe nobody reads stops.
- `env` replaces the whole environment: add to `inherited_environment()`.
- `Limits.memory` works on Windows and Linux, not on macOS.

## Tree

- A child and all it starts end with this process, however it ends, and also when `wait` sees the
  child end. Only `detached` escapes.
- Windows uses a job object. On POSIX, a group with a watcher process that outlives this one just
  enough to kill it.
- On POSIX a child is not in the group of the terminal: Ctrl+C reaches only this process, and a
  child that reads the terminal stops.

## Windows

- Without a console of its own, this process launches children without a window; with one, they
  share it.
- A child inherits only its three pipes and what `inherit` names, so a lock or a pipe of another
  child does not stay open in it. `handle_keep` keeps an inherited one from its own children.
- `write` sends at most 4 KB at a time: a larger write than the free room would deliver nothing.
- Tests: `mirai test std/subprocess`.
