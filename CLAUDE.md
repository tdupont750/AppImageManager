# AppImage Manager

`aim.sh` is the whole project: a single bash script that extracts AppImages and runs them under bubblewrap, or, for apps added with `add unsandboxed`, stores and runs the original file. Usage and sandbox policy are in `README.md` and `docs/`; keep them, `usage()` (the overview) and `command_usage()` (one text per command) in sync with the code. Every command and option needs its help text.

## Checks

There is no test suite. Before committing:

```bash
bash -n aim.sh
shellcheck aim.sh
AIM_ROOT=<temp dir> ./aim.sh run <id> --dry-run   # needs <temp dir>/<id>/app/AppRun, executable
```

- Always set `AIM_ROOT` to a temp dir when testing, so real app data is not touched. Set `XDG_DATA_HOME` to one too, or `add` and `desktop add` write to the real menu (or pass `add --no-desktop`).
- `--dry-run` returns before the cleanup trap and the `bwrap` call. To cover those, put a stub `bwrap` first on `PATH` and do a normal `run`.
- The devcontainer has `bwrap`, `squashfs-tools` and `shellcheck`. `bwrap --proc` fails there with "Can't mount proc" unless the container was started with `--security-opt unmask=ALL`. Do not change `aim.sh` to work around this; for tests, use a `bwrap` wrapper on `PATH` that swaps `--proc /proc` for `--ro-bind /proc /proc`.
- Fixture AppImage: `mksquashfs src fs.sqfs`, then `cat /bin/true fs.sqfs > T.AppImage`, where `src/AppRun` is an executable script.
- The devcontainer has no Wayland, audio or GPU. Say so when something was not tested for real.

## Security invariants

Do not weaken these without asking:

- Deny by default. New host access needs a flag, and a row in the policy table in `docs/sandbox.md`.
- Never bind the host home, the whole host `XDG_RUNTIME_DIR`, or a D-Bus socket. Bind individual sockets only.
- The app's own `data` is the only directory of an app mounted at its host path (for drag and drop). Never mount its parent: `policy/` is next to it.
- `--share-net` only with `--net`, or a `net` setting the user saved with `config set`.
- Saved settings live in `<id>/policy/`, outside every directory mounted in the sandbox. Read them only through `read_saved`; an invalid one makes `run` abort, never fall back to the default.
- `remove` must delete any saved setting that grants more than its default (today only `net`).
- An id derived from a file given in place of an app-id (`resolve_target`) may only select an installed app, never store or run the file. `rollback`, `remove` and `config` must ask before using it, and so must any new command that deletes, downgrades or grants something.
- Any command may default to the AppImage in the working directory (`default_image`), but one that deletes, downgrades or grants something must ask first, and `--yes` must never be combined with the default. Default only if the argument is missing: an empty one (an unset variable in a script) is an error.
- `/app` stays read-only, and the environment stays `--clearenv` plus an explicit list.
- Call `check_id` before building any path from an app id; those paths reach `rm -rf`.
- Ids derived from an AppImage are attacker-controlled. Only an explicit id, or an `update` the user confirmed (prompt or `--yes`), may attach an image to existing data.
- Do not add steps that execute an AppImage on the host. The only exception is `run_unsandboxed`. Unpack with `unsquashfs` only; if it is missing, fail through `need_unsquashfs`.
- The type of `<id>/app` is the mode: directory = sandboxed, regular file = unsandboxed. Only `add unsandboxed` may create the file, and no command may switch the mode of an installed app. Check it with `app_mode` or `is_image`, which reject symlinks.
- `update --yes` needs an explicit id for an unsandboxed app; a derived one always needs the prompt. `cmd_update` must look for an unsandboxed target before calling `extract_image`, so that no update switches the mode. `add` may derive an id in either mode, only through `pick_new_id`, which refuses an id whose directory exists. Read the metadata of unsandboxed apps only through `unpack_metadata`.
- Menu entries are generated, never copied from the image, and carry no sandbox flags. Image metadata goes through `image_file` and the checks next to it. Replace or delete an entry only if `owns_desktop_entry`.
- Never touch `~/.var/app` (Flatpak).

## Conventions

- `parse_args` validates the whole command line before any side effect and sets the `COMMAND`/`OPT_*` globals; `cmd_*` functions only read them. In between, `resolve_target` sets `OPT_ID` if a file was given in its place. Reject unknown options and extra arguments, never ignore them.
- Usage errors exit 2 (`usage_error`), everything else exits 1 (`die`).
- Whether an argument is a file or an app-id is decided by its spelling (`is_file_arg`), never by what exists on disk.
- `list`, `status` and `run --dry-run` never write to disk, except for the temporary directory that `resolve_target` deletes before it returns. `resolve_policy` and `build_sandbox_args` must not either.

## Gotchas

- EXIT traps fire after functions return, so they must not reference `local` variables (`set -u` aborts the trap). Expand and quote values when setting the trap.
- `bwrap` applies mounts in argument order: mount a parent before its children.
- Do not `exec bwrap`: the cleanup trap would never run.
- `run` holds its lock on fd 9, a handle on the app's host directory. Keep closing it for `bwrap`, or the sandbox inherits it.
- `update` and `rollback` swap `app`, `app.new` and `app.old` by rename. Keep every intermediate state recoverable by `rollback`.
- `TEMP/` is gitignored local notes. Tracked files must not refer to it as if it were in the repo.
