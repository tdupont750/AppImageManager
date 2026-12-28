# Commands

```bash
./aim.sh add bwrap ~/Downloads/Editor.AppImage                       # app id from metadata
./aim.sh add bwrap ~/Downloads/Editor.AppImage org.example.Editor    # explicit app id
./aim.sh add unsandboxed ~/Downloads/Editor.AppImage                 # no sandbox, see unsandboxed.md
./aim.sh run org.example.Editor
./aim.sh run org.example.Editor --net -- file.txt   # args after -- go to the app
./aim.sh update ~/Downloads/Editor-2.0.AppImage       # asks first, -y to skip
./aim.sh rollback org.example.Editor                 # back to the previous version
./aim.sh list
./aim.sh status --all                                 # setup and all apps
./aim.sh status org.example.Editor                    # one app and its sandbox settings
./aim.sh explore org.example.Editor                   # open its data in the file manager
./aim.sh config set org.example.Editor net yes        # save a setting for later runs
./aim.sh config reset org.example.Editor net          # forget it
./aim.sh remove app-only org.example.Editor              # keeps app data
./aim.sh remove purge org.example.Editor                 # deletes everything, asks first
```

To start an app from the application menu (KDE and other desktops):

```bash
./aim.sh desktop add org.example.Editor       # add it, or rewrite its entry
./aim.sh desktop refresh --all                # rewrite all existing entries, or give an app-id
./aim.sh desktop remove org.example.Editor    # remove it again
./aim.sh desktop explore                      # open the directory of the entries
```

`add` creates the entry itself unless you pass `--no-desktop`; if the entry cannot be written, the app is still added, with a warning. The entry runs the app with its [saved settings](sandbox.md#saved-settings), so use `config set` to change what it may access. `update` and `rollback` refresh the entry, `remove` deletes it. If you move the script, run `desktop refresh --all`: the entries contain its path. `refresh` only rewrites entries that exist, so it does not bring back one you removed. Changes you made to an entry yourself are lost whenever it is rewritten. If you move the storage directory, aim no longer recognizes its entries: delete them, then run `desktop add` for each app. `desktop explore` takes no app-id, since all entries are in one directory, which other programs use too; those of aim are named `aim-<app-id>.desktop`. The paths of the script and of the storage directory may contain only ASCII letters, digits, spaces and `_./@+,:~-`.

To type `aim` instead of the script's path:

```bash
./aim.sh --add-alias       # adds a marked line to ~/.bashrc and ~/.zshrc, asks for each
./aim.sh --remove-alias    # removes it again
```

These edit only startup files that already exist. If you move the script, run both again, removing first.

Apart from temporary files, the only things written outside the storage directory are this alias and menu entries (`~/.local/share/applications/aim-<app-id>.desktop`, or under `XDG_DATA_HOME`).

App ids are reverse-DNS style; letters, digits, `.`, `_` and `-` are allowed. If you omit the id, `add` and `update` show the one they pick, using the first of these that works:

1. The AppStream `<id>` in the image's metainfo
2. The name of its `.desktop` file, as `local.<name>` if it is not reverse-DNS
3. The AppImage file name without version and architecture, as `local.<name>`

The AppImage controls this metadata, so it could claim another app's id. For that reason `add` refuses a derived id that already has data; pass the id explicitly to reuse the data. `update` asks for confirmation instead.

## Selecting an app

`<app-id>` in a command's help selects an installed app. Instead of the full id you can give a part of it or an AppImage file, or give nothing:

```bash
./aim.sh run org.example.Editor
./aim.sh run editor                              # a part of the id
./aim.sh run ~/Downloads/Editor.AppImage         # a file
cd ~/Downloads && aim add && aim run             # nothing: the only AppImage here
```

**A part of an id** is matched ignoring case, among installed apps only. The first of these that matches anything decides:

1. The whole id (used as given, with no message)
2. The whole id, in another case
3. The start of an id
4. Any part of an id

- More than one match in the deciding step is an error (exit status 2) that lists them. No match leaves the usual "not installed" error.
- A match is printed on stderr. Scripts should pass the full id: what a part matches changes as apps come and go.
- `add` takes its id as given, since the app is not installed yet.

**A file** only selects the installed app, by the id found in it. An argument is a file if it contains a `/` or ends in `.AppImage` (in any case), so app-ids must not end in `.AppImage`.

- `run` starts the installed version, even if the file is a newer one, and never adds anything. For a sandboxed app, it warns on stderr if the file's version (from its desktop file or metainfo) differs from the installed one.
- If you added the app under an id of your own, its file does not lead to it; pass that id. An id taken from the file name changes if you rename the file.

**Nothing**: commands use the AppImage in the working directory, provided there is exactly one, and print which one that is. `status` shows everything instead if there is no AppImage or more than one; `status --all` always does. `status net` and `config reset net` mean the key `net`, so app-ids must not be the name of a `status` key.

**When it asks.** A file or a part of an id could name the wrong app, and the working directory's file could claim another app's id. `rollback`, `remove` and `config` therefore ask first, unless the id was given in full. `add unsandboxed` asks first if you did not name the file. `run`, `status`, `explore` and `desktop` never ask. `--yes` does not exist for `rollback`, `remove` and `config`, and does not skip this.

- `remove data-only` and `remove purge` have you type the id, which must be exact. `data-only` is refused while the app runs.
- `update --yes` needs the file, and an exact id (for an unsandboxed app, as before).
- `status <app-id> <key>` needs the exact id, so that a script's `installed` check does not say yes to a part.

## Run options


| Option | Effect |
|---|---|
| `--net`, `--no-net` | Network access (default: no) |
| `--wayland`, `--no-wayland` | Wayland socket (default: yes) |
| `--x11`, `--no-x11` | X11 socket of the local display. X11 has no isolation between clients (default: no) |
| `--audio`, `--no-audio` | PipeWire and PulseAudio sockets (default: yes) |
| `--gpu`, `--no-gpu` | `/dev/dri` and related `/sys` paths (default: yes) |
| `--clear-cache` | Empty the app's cache before starting |
| `--dry-run` | Print the `bwrap` command instead of running it; changes nothing on disk, apart from a temporary directory if the app is given as a file |
| `--gui-errors` | Also show aim's own errors with `kdialog` or `notify-send`. Used by menu entries; errors of the app itself go to the journal |

Options go after the command. Unknown options and extra arguments are errors (exit status 2), and nothing is changed. `aim.sh --help` prints an overview; `aim.sh <command> --help` or `aim.sh help <command>` explains one command and its options.

`status <app-id> <key>` prints a single value for use in scripts. Keys: `dir`, `installed`, `sandbox`, `rollback`, `desktop`, `net`, `wayland`, `x11`, `audio`, `gpu`. All but `dir` are `yes` or `no`; the last five are what `run` uses without options, and are an error for unsandboxed apps. `sandbox` is an error if the app is not installed.
